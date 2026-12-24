defmodule Pluck.Watch do
  @moduledoc false
  # Follows each labeled test while it runs, and fails it when a function it names was never called.
  #
  # One process does this for the whole run, with one trace session. Opening a session takes
  # milliseconds in which no other test can open one, so a session for each test would make a large
  # suite wait. A function is traced from the first test that names it to the end of the run.
  use GenServer

  def start(context) do
    labels = Pluck.labels(context)

    cond do
      labels == [] -> :ok
      # The test's module and a case it shares may both use Pluck.
      Process.put(__MODULE__, :watching) == :watching -> :ok
      Pluck.reason(context) == nil -> start(self(), labels)
      true -> raise "this test names a function, and says that it names none. Remove one of them"
    end
  end

  defp start(test, labels) do
    # Not linked: it outlives the test that happens to be the first.
    with {:error, {:already_started, _}} <- GenServer.start(__MODULE__, nil, name: __MODULE__),
         do: :ok

    missing = GenServer.call(__MODULE__, {:watch, test, labels}, :infinity)

    ExUnit.Callbacks.on_exit(fn ->
      called = GenServer.call(__MODULE__, {:finish, test}, :infinity)
      problems = for label <- labels, why = problem(label, missing, called), do: why

      # No stack trace: it would show only Pluck, and the test's own line is printed already.
      if problems != [],
        do: reraise(ExUnit.AssertionError, [message: Enum.join(problems, "\n")], [])
    end)
  end

  defp problem(label, missing, called) do
    labeled = "This test is labeled as checking #{Pluck.name(label)}"
    mfa = Pluck.mfa(label)

    cond do
      is_map_key(called, label) ->
        nil

      mfa in missing ->
        "#{labeled}, and there is no such function.#{instead(mfa, called)}"

      is_map_key(called, mfa) ->
        "#{labeled}. It called #{Pluck.name(mfa)}, but never with those values."

      is_map_key(called, {:elsewhere, label}) ->
        "#{labeled}, and never called it. It did run meanwhile, in a process that works for no " <>
          "test, such as a server that started with the app. If this test asked that server, name " <>
          "the function it asked with."

      true ->
        "#{labeled}, and never called it.#{instead(mfa, called)}"
    end
  end

  # A function with a default argument has a name for each arity, and a label often has the wrong one.
  defp instead({module, function, _}, called) do
    case for {{^module, ^function, arity} = mfa, true} when is_integer(arity) <- called,
             do: Pluck.name(mfa) do
      [] -> ""
      names -> " It called #{names |> Enum.sort() |> Enum.join(" and ")}."
    end
  end

  # `tests` holds, for each running test, its labels, what it has called, and the counts of the busy
  # functions it names from before it began. `spawned` is the test whose process started this one,
  # itself or through others. `strangers` work for no running test, as far as anyone could tell when
  # they called, and are kept with who they said they work for. `elsewhere` is when such a process
  # last called each function, in calls heard.
  @impl true
  def init(nil) do
    Pluck.Counts.keep_up()
    session = :trace.session_create(:pluck, self(), [])

    # `:arity` keeps the arguments, which can hold private data, out of the trace.
    :trace.process(session, :all, true, [:call, :arity])
    names = Pluck.Names.trace(session)

    {:ok,
     %{
       session: session,
       values: %{},
       heard: 0,
       busy: MapSet.new(),
       tests: %{},
       spawned: %{},
       names: names,
       room: 10_000,
       strangers: %{},
       elsewhere: %{},
       finishing: %{}
     }}
  end

  @impl true
  def handle_call({:watch, test, labels}, _from, state) do
    mfas = labels |> Enum.map(&Pluck.mfa/1) |> Enum.uniq()
    missing = Enum.reject(mfas, &Pluck.Functions.exists?/1)
    state = Enum.reduce(mfas -- missing, state, &trace(&1, labels, &2))
    busy = Enum.filter(mfas -- missing, &(&1 in state.busy))
    before = Map.new(busy, &{&1, Pluck.Counts.read(state.session, &1)})

    # Every process the test starts reports itself first, and passes that on to those it starts.
    :trace.process(state.session, test, true, [:procs, :set_on_spawn])

    state =
      put_in(state.tests[test], %{labels: labels, called: %{}, before: before, since: state.heard})

    {:reply, missing, %{state | strangers: %{}}}
  end

  # Answered once every call made up to now has been reported.
  def handle_call({:finish, test}, {cleanup, _} = from, state) do
    # What the test left to `on_exit` ran just now, in the process that asks.
    state = put_in(state.spawned[cleanup], test)
    delivered = :trace.delivered(state.session, :all)
    {:noreply, put_in(state.finishing[delivered], {test, from})}
  end

  # Traces the function in every arity, for the message about a wrong one. That is done once, and
  # again when a test loaded the module anew, which drops the trace without a word. The labels that
  # name values keep their order, since the VM's reports go by it.
  defp trace(mfa, labels, state) do
    known = Map.get(state.values, mfa, [])

    values =
      Enum.uniq(known ++ for(label <- labels, label != mfa, Pluck.mfa(label) == mfa, do: label))

    state = put_in(state.values[mfa], values)

    cond do
      lost?(mfa, state) -> trace_every_arity(mfa, state)
      values != known -> report(mfa, state)
      true -> :ok
    end

    state
  end

  defp trace_every_arity({module, function, _}, state) do
    :trace.function(state.session, {module, function, :_}, true, [:local])

    for {{^module, ^function, _} = mfa, _} <- state.values do
      if mfa in state.busy, do: Pluck.Counts.trace(state.session, mfa)
      report(mfa, state)
    end
  end

  defp lost?(mfa, state) do
    if mfa in state.busy,
      do: not Pluck.Counts.on?(state.session, mfa),
      else: :trace.info(state.session, mfa, :traced) != {:traced, :local}
  end

  # Which calls send a message: all, or for a busy function only those with values a label names.
  defp report(mfa, state) do
    busy? = mfa in state.busy

    match =
      case state.values[mfa] || [] do
        [] -> not busy?
        labels -> match(mfa, labels, busy?)
      end

    :trace.function(state.session, mfa, match, [:local])
  end

  # The VM compares the arguments and sends only which labels they fit, one true or false for each.
  defp match({_, _, arity}, labels, only_fitting?) do
    variables = for n <- 1..arity, do: :"$#{n}"

    fits =
      for {_, _, args} <- labels do
        variables |> Enum.zip(args) |> Enum.flat_map(&conditions/1) |> all()
      end

    guards = if only_fitting?, do: [List.to_tuple([:orelse | fits])], else: []
    [{variables, guards, [{:message, fits}]}]
  end

  defp conditions({_at, :_}), do: []

  defp conditions({at, tuple}) when is_tuple(tuple) do
    size = tuple_size(tuple)
    parts = for n <- 1..size//1, do: {{:element, n, at}, elem(tuple, n - 1)}
    [{:is_tuple, at}, {:"=:=", {:size, at}, size} | Enum.flat_map(parts, &conditions/1)]
  end

  defp conditions({at, value}), do: [{:"=:=", at, {:const, value}}]

  # Stops at the first that is false, so `element` never reads past a shorter tuple.
  defp all([condition]), do: condition
  defp all([condition | rest]), do: {:andalso, condition, all(rest)}

  @impl true
  def handle_info({:trace, pid, :call, {:erlang, :put, 2}, name}, state) do
    names = Pluck.Names.note(state.names, pid, name)
    {:noreply, %{state | names: names, strangers: Map.delete(state.strangers, pid)}}
  end

  def handle_info({:trace, pid, :call, mfa}, state),
    do: {:noreply, pid |> credit([mfa], state) |> heard(mfa)}

  def handle_info({:trace, pid, :call, mfa, fits}, state) do
    labels = for {label, true} <- Enum.zip(state.values[mfa], fits), do: label
    {:noreply, pid |> credit([mfa | labels], state) |> heard(mfa)}
  end

  def handle_info({:trace, pid, :spawned, parent, _mfa}, state) do
    case if(is_map_key(state.tests, parent), do: parent, else: state.spawned[parent]) do
      nil ->
        {:noreply, state}

      test ->
        state = %{state | strangers: Map.delete(state.strangers, pid)}
        {:noreply, put_in(state.spawned[pid], test)}
    end
  end

  def handle_info({:trace_delivered, :all, delivered}, state) do
    {{test, from}, state} = pop_in(state.finishing[delivered])
    GenServer.reply(from, called(test, state))

    tests = Map.delete(state.tests, test)
    spawned = Map.reject(state.spawned, fn {_, by} -> by == test end)
    # A call from before the tests that run now says nothing about them.
    since =
      tests |> Enum.map(fn {_, %{since: since}} -> since end) |> Enum.min(fn -> :infinity end)

    elsewhere = Map.filter(state.elsewhere, fn {_, at} -> at >= since end)
    {:noreply, make_room(%{state | tests: tests, spawned: spawned, elsewhere: elsewhere})}
  end

  # The rest of what `:procs` reports, such as links and exits.
  def handle_info(_message, state), do: {:noreply, state}

  defp credit(pid, called, state) do
    who = state.strangers[pid] || [pid | Pluck.Names.now(state.names, pid)]

    case if(is_map_key(state.strangers, pid), do: [], else: tests_of(who, state)) do
      [] ->
        now = Map.new(called, &{{&1, who}, state.heard})
        elsewhere = Map.merge(state.elsewhere, now)
        %{state | strangers: Map.put(state.strangers, pid, who), elsewhere: elsewhere}

      tests ->
        called = Map.new(called, &{&1, true})

        Enum.reduce(
          tests,
          state,
          &update_in(&2.tests[&1].called, fn c -> Map.merge(c, called) end)
        )
    end
  end

  # The tests that a process works for: itself, or whoever it names. Each of those is a test, or was
  # started by one, or names one, as a server does that asked a task of the app to do the work.
  defp tests_of([pid | _], %{tests: tests}) when is_map_key(tests, pid), do: [pid]

  defp tests_of(who, state) do
    who
    |> Enum.flat_map(&[&1, state.spawned[&1] | Pluck.Names.now(state.names, &1)])
    |> Enum.filter(&is_map_key(state.tests, &1))
    |> Enum.uniq()
  end

  # The counts start before the messages stop, so no call falls between them. They start at zero,
  # so they hold nothing from before the tests that run now.
  defp heard(state, mfa) do
    state = %{state | heard: state.heard + 1}

    if mfa not in state.busy and Pluck.Counts.behind?(state.heard) do
      Pluck.Counts.trace(state.session, mfa)
      state = update_in(state.busy, &MapSet.put(&1, mfa))
      report(mfa, state)
      state
    else
      state
    end
  end

  # When the test loaded the module of a label again, nothing followed the new code. The label gets
  # the benefit of the doubt.
  defp called(test, state) do
    %{labels: labels, called: called, before: before, since: since} = state.tests[test]

    others =
      for label <- labels,
          not is_map_key(called, label),
          mfa = Pluck.mfa(label),
          Pluck.Functions.exists?(mfa),
          into: %{} do
        cond do
          lost?(mfa, state) ->
            {label, true}

          mfa in state.busy and counted?(mfa, before[mfa], test, state) ->
            {mfa, true}

          who = elsewhere(label, since, state) ->
            {if(test in who, do: label, else: {:elsewhere, label}), true}

          true ->
            {nil, true}
        end
      end

    others |> Map.delete(nil) |> Map.merge(called)
  end

  # The tests behind the calls that seemed to come from no test. Two processes report on their own,
  # so a task's call can arrive before the news of who started the server that asked for it.
  defp elsewhere(label, since, state) do
    calls = for {{^label, who}, at} <- state.elsewhere, at >= since, do: who
    if calls != [], do: Enum.flat_map(calls, &tests_of(&1, state))
  end

  defp counted?(mfa, before, test, state) do
    state.session
    |> Pluck.Counts.read(mfa)
    |> Enum.any?(fn {pid, count} -> count != before[pid] and worked_for?(pid, test, state) end)
  end

  # The counts don't say when a process called, so a server that changed who it works for since the
  # test began counts for each of them.
  defp worked_for?(pid, test, state) do
    Enum.any?([pid | Pluck.Names.ever(state.names, pid)], fn one ->
      one == test or state.spawned[one] == test or test in Pluck.Names.ever(state.names, one)
    end)
  end

  # Names add up over a long run, and those of processes that have ended soon say nothing.
  defp make_room(%{names: names, room: room} = state) when map_size(names) > room do
    names = Pluck.Names.forget(names, Map.merge(state.spawned, state.tests))
    %{state | names: names, room: max(10_000, 2 * map_size(names))}
  end

  defp make_room(state), do: state
end
