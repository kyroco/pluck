defmodule Pluck.Callers do
  @moduledoc false
  # An ExUnit formatter that notes which tests call one function, or every function of the project's
  # apps. No test has to know about it, so it follows every process: which test each one is, who
  # started it, and who it says it works for.
  use GenServer

  @impl true
  def init(_opts) do
    Pluck.Run.add([:started])
    session = :trace.session_create(:pluck_callers, self(), [])
    asked = Pluck.Run.given()

    # An app that does not have the function cannot call it, so its tests run untouched.
    names =
      if trace(session, asked) do
        # ExUnit labels each test's process with the test's module and name.
        label = [{[:"$1"], [], [{:message, :"$1"}]}]
        :trace.function(session, {Process, :set_label, 1}, label, [])

        # What a test left to `on_exit` runs in a process that ExUnit starts after it.
        cleanup = [{[:"$1", :_], [], [{:message, :"$1"}]}]
        Code.ensure_loaded!(ExUnit.OnExitHandler)
        :trace.function(session, {ExUnit.OnExitHandler, :run, 2}, cleanup, [])
        :trace.process(session, :all, true, [:call, :arity, :procs])
        Pluck.Run.add([:function_exists])
        Pluck.Names.trace(session)
      end

    {:ok,
     %{
       session: session,
       asked: asked,
       labels: %{},
       parents: %{},
       cleanups: %{},
       names: names || %{},
       fit: MapSet.new(),
       ran: %{}
     }}
  end

  # Only a call with the values asked for sends a message. All others are counted.
  defp trace(session, {:function, {module, _, args} = label}) when is_list(args) do
    Code.ensure_loaded?(module) and
      :trace.function(session, Pluck.mfa(label), [{args, [], []}], [:local]) > 0 and
      follow(session, [module])
  end

  defp trace(session, {:function, {module, _, _} = mfa}),
    do:
      Code.ensure_loaded?(module) and Pluck.Counts.trace(session, mfa) > 0 and
        follow(session, [module])

  defp trace(session, {:apps, apps}) do
    modules = for app <- apps, module <- modules(app), Code.ensure_loaded?(module), do: module
    for module <- modules, do: Pluck.Counts.trace(session, {module, :_, :_})
    modules != [] and follow(session, modules)
  end

  # A test can load a module again, and the calls to the new code count too.
  defp follow(session, modules) do
    for module <- modules, do: Pluck.Counts.mark(session, module)
    Pluck.Counts.trace_new_code(session)
    true
  end

  defp modules(app) do
    Application.load(app)
    Application.spec(app, :modules) || []
  end

  @impl true
  def handle_info(message, state), do: {:noreply, note(message, state)}

  defp note({:trace, pid, :call, {Process, :set_label, 1}, {_module, _name} = label}, state),
    do: put_in(state.labels[pid], label)

  defp note({:trace, pid, :call, {:erlang, :put, 2}, name}, state),
    do: %{state | names: Pluck.Names.note(state.names, pid, name)}

  defp note({:trace, pid, :call, _mfa}, state), do: %{state | fit: MapSet.put(state.fit, pid)}

  defp note({:trace, pid, :call, {ExUnit.OnExitHandler, :run, 2}, test}, state),
    do: put_in(state.cleanups[pid], test)

  defp note({:trace, parent, :spawn, child, _mfa}, state),
    do: put_in(state.parents[child], state.cleanups[parent] || parent)

  defp note(_message, state), do: state

  @impl true
  def handle_cast({:test_finished, %{state: {left_out, _}}}, state)
      when left_out in [:excluded, :skipped, :invalid],
      do: {:noreply, state}

  def handle_cast({:test_finished, test}, state),
    do: {:noreply, put_in(state.ran[{test.module, test.name}], test)}

  def handle_cast({:suite_finished, _times}, state) do
    state = drain(:trace.delivered(state.session, :all), state)
    Pluck.Run.add(found(state.asked, state))
    :trace.session_destroy(state.session)
    {:noreply, state}
  end

  def handle_cast(_event, state), do: {:noreply, state}

  defp found({:function, {module, _, args} = asked}, state) do
    pids =
      if is_list(args), do: state.fit, else: Map.keys(Pluck.Counts.read(state.session, asked))

    found =
      for pid <- pids, test <- tests_of(pid, state), uniq: true do
        if test, do: {:test, Pluck.Run.describe(state.ran[test])}, else: {:no_test, pid}
      end

    [lost([module], state) | found]
  end

  defp found({:apps, _}, %{ran: ran}) when ran == %{}, do: []

  defp found({:apps, apps}, state) do
    written =
      for app <- apps,
          module <- modules(app),
          Code.ensure_loaded?(module),
          {mfa, file, line} <- Pluck.Functions.written(module),
          do: {app, mfa, file, line}

    # One function at a time, since thousands of processes may have called each of thousands.
    {called, _} =
      for {_, mfa, _, _} <- written, reduce: {%{}, %{}} do
        {called, known} ->
          pids = state.session |> Pluck.Counts.read(mfa) |> Map.keys()

          known =
            Enum.reduce(pids, known, &Map.put_new_lazy(&2, &1, fn -> tests_of(&1, state) end))

          tests = pids |> Enum.flat_map(&known[&1]) |> Enum.uniq()
          add = fn test, called -> Map.update(called, test, [mfa], &[mfa | &1]) end
          {Enum.reduce(tests, called, add), known}
      end

    app = Mix.Project.config()[:app]

    ran =
      for {id, test} <- state.ran, do: {:ran, app, Pluck.Run.describe(test), called[id] || []}

    # What the app's author wrote, without what sits in its test folder.
    own =
      for {^app, mfa, file, line} <- written,
          not String.starts_with?(Path.relative_to_cwd(file || ""), "test/"),
          do: {:written, app, mfa, file, line}

    modules = for {_, {module, _, _}, _, _} <- written, uniq: true, do: module
    [lost(modules, state), {:in_no_test, called[nil] || []} | ran ++ own]
  end

  defp lost(modules, state),
    do: {:lost, Enum.filter(modules, &Pluck.Counts.loaded_again?(state.session, &1))}

  defp drain(delivered, state) do
    receive do
      {:trace_delivered, :all, ^delivered} -> state
      message when elem(message, 0) == :trace -> drain(delivered, note(message, state))
    end
  end

  # A process that says who it works for is believed before the one that started it. One that said
  # so more than once worked for each of them, and nobody can tell which call was for whom.
  defp tests_of(pid, state) do
    named = fn name ->
      for who <- Pluck.Names.written(state.names, pid, name),
          test = Enum.find_value(who, &test_of(&1, state)),
          uniq: true,
          do: test
    end

    with [] <- named.(:"$callers"), [] <- named.(:"$ancestors"), do: [test_of(pid, state)]
  end

  defp test_of(pid, state) do
    label = state.labels[pid]

    if is_map_key(state.ran, label),
      do: label,
      else: state.parents[pid] && test_of(state.parents[pid], state)
  end
end
