defmodule Pluck.Watch do
  @moduledoc false
  # Follows each labeled test while it runs, and fails it when a function it names was never called.
  #
  # One process does this for the whole run, with one trace session. Opening a session takes
  # milliseconds in which no other test can open one, so a session for each test would make a large
  # suite wait. A function is traced from the first test that names it to the end of the run.
  use GenServer

  def start(context) do
    case Pluck.labels(context) do
      [] -> :ok
      labels -> start(self(), labels)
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

  # `tests` holds what each running test has called, and the processes to forget when it ends.
  # `spawned` is the test whose process started this one, itself or through others. `noted` is who a
  # process says it works for, when that is a running test. `strangers` work for none of them.
  @impl true
  def init(nil) do
    session = :trace.session_create(:pluck, self(), [])
    Pluck.Names.trace(session)

    # `:arity` keeps the arguments, which can hold private data, out of the trace.
    :trace.process(session, :all, true, [:call, :arity])

    {:ok,
     %{
       session: session,
       values: %{},
       tests: %{},
       spawned: %{},
       noted: %{},
       strangers: MapSet.new(),
       finishing: %{}
     }}
  end

  @impl true
  def handle_call({:watch, test, labels}, _from, state) do
    mfas = labels |> Enum.map(&Pluck.mfa/1) |> Enum.uniq()
    missing = Enum.reject(mfas, &Pluck.Functions.exists?/1)
    state = Enum.reduce(mfas -- missing, state, &trace(&1, labels, &2))

    # Every process the test starts reports itself first, and passes that on to those it starts.
    :trace.process(state.session, test, true, [:procs, :set_on_spawn])
    state = put_in(state.tests[test], %{called: %{}, processes: []})
    {:reply, missing, %{state | strangers: MapSet.new()}}
  end

  # Answered once every call made up to now has been reported.
  def handle_call({:finish, test}, from, state) do
    delivered = :trace.delivered(state.session, :all)
    {:noreply, put_in(state.finishing[delivered], {test, from})}
  end

  # Traces the function in every arity, for the message about a wrong one. That is done once, and
  # again when a test loaded the module anew, which drops the trace without a word. The labels that
  # name values keep their order, since the VM's reports go by it.
  defp trace({module, function, _} = mfa, labels, state) do
    known = Map.get(state.values, mfa, [])

    values =
      Enum.uniq(known ++ for(label <- labels, label != mfa, Pluck.mfa(label) == mfa, do: label))

    lost? = :trace.info(state.session, mfa, :traced) != {:traced, :local}

    if lost? do
      :trace.function(state.session, {module, function, :_}, true, [:local])

      for {{^module, ^function, _} = other, [_ | _] = values} <- state.values,
          other != mfa,
          do: :trace.function(state.session, other, match(other, values), [:local])
    end

    if values != [] and (lost? or values != known),
      do: :trace.function(state.session, mfa, match(mfa, values), [:local])

    put_in(state.values[mfa], values)
  end

  # The VM compares the arguments and sends only which labels they fit, one true or false for each.
  defp match({_, _, arity}, labels) do
    variables = for n <- 1..arity, do: :"$#{n}"

    fits =
      for {_, _, args} <- labels do
        variables |> Enum.zip(args) |> Enum.flat_map(&conditions/1) |> all()
      end

    [{variables, [], [{:message, fits}]}]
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
  def handle_info({:trace, pid, :call, {:erlang, :put, 2}, {_name, who} = name}, state) do
    tests = Enum.filter(who, &is_map_key(state.tests, &1))

    if tests == [] and not is_map_key(state.noted, pid) do
      {:noreply, state}
    else
      state = %{state | noted: Pluck.Names.note(state.noted, pid, name)}
      state = %{state | strangers: MapSet.delete(state.strangers, pid)}
      {:noreply, Enum.reduce(tests, state, &remember(&2, &1, pid))}
    end
  end

  def handle_info({:trace, pid, :call, mfa}, state), do: {:noreply, credit(pid, [mfa], state)}

  def handle_info({:trace, pid, :call, mfa, fits}, state) do
    labels = for {label, true} <- Enum.zip(state.values[mfa], fits), do: label
    {:noreply, credit(pid, [mfa | labels], state)}
  end

  def handle_info({:trace, pid, :spawned, parent, _mfa}, state) do
    case if(is_map_key(state.tests, parent), do: parent, else: state.spawned[parent]) do
      nil -> {:noreply, state}
      test -> {:noreply, remember(put_in(state.spawned[pid], test), test, pid)}
    end
  end

  def handle_info({:trace_delivered, :all, delivered}, state) do
    {{test, from}, state} = pop_in(state.finishing[delivered])
    {%{called: called, processes: processes}, state} = pop_in(state.tests[test])
    GenServer.reply(from, called)

    {ours, noted} = Map.split(state.noted, processes)

    others =
      Map.filter(ours, fn {_, names} ->
        names |> Map.values() |> Enum.concat() |> Enum.any?(&is_map_key(state.tests, &1))
      end)

    spawned = Map.drop(state.spawned, processes)
    {:noreply, %{state | spawned: spawned, noted: Map.merge(noted, others)}}
  end

  # The rest of what `:procs` reports, such as links and exits.
  def handle_info(_message, state), do: {:noreply, state}

  defp remember(state, test, pid), do: update_in(state.tests[test].processes, &[pid | &1])

  defp credit(_pid, _called, %{tests: tests} = state) when tests == %{}, do: state

  defp credit(pid, called, state) do
    case works_for(pid, state) do
      [] ->
        %{state | strangers: MapSet.put(state.strangers, pid)}

      tests ->
        called = Map.new(called, &{&1, true})

        Enum.reduce(
          tests,
          state,
          &update_in(&2.tests[&1].called, fn c -> Map.merge(c, called) end)
        )
    end
  end

  defp works_for(pid, state) do
    cond do
      is_map_key(state.tests, pid) ->
        [pid]

      MapSet.member?(state.strangers, pid) ->
        []

      true ->
        [state.spawned[pid] | Pluck.Names.helped(pid, state.noted)]
        |> Enum.filter(&is_map_key(state.tests, &1))
        |> Enum.uniq()
    end
  end
end
