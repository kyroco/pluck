defmodule Pluck.Callers do
  @moduledoc false
  # An ExUnit formatter that notes which tests call one function, or every function of the project's
  # apps. No test has to know about it, so it follows every process: which test each one is, who
  # started it, and who it says it works for.
  use GenServer

  @impl true
  def init(opts) do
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
       ran: %{},
       setups: %{},
       files: %{},
       tests: %{},
       skipped: MapSet.new(),
       partial: MapSet.new(),
       cut_short: opts[:only_test_ids] != nil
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

  defp note({:trace, parent, :spawn, child, {ExUnit.OnExitHandler, _, _}}, state),
    do: put_in(state.parents[child], state.cleanups[parent] || parent)

  defp note({:trace, parent, :spawn, child, mfa}, state) do
    state = put_in(state.parents[child], parent)
    if module = sets_up(mfa), do: put_in(state.setups[child], module), else: state
  end

  defp note(_message, state), do: state

  # ExUnit runs a module's `setup_all` in a process of its own, before any test of the module. The
  # process has no label, but the function it starts with holds the module.
  defp sets_up({:erlang, :apply, [fun, []]}) when is_function(fun) do
    with {:module, ExUnit.Runner} <- Function.info(fun, :module),
         {:env, held} <- Function.info(fun, :env),
         %{name: module} <- Enum.find(held, &is_struct(&1, ExUnit.TestModule)),
         do: module,
         else: (_ -> nil)
  end

  defp sets_up(_mfa), do: nil

  @impl true
  def handle_cast({:module_started, module}, state),
    do:
      {:noreply,
       %{
         state
         | files: Map.put(state.files, module.name, module.file),
           tests:
             Map.put(state.tests, module.name, Enum.map(module.tests, &{module.name, &1.name}))
       }}

  # Its `setup_all` failed, so nobody knows what the test calls.
  def handle_cast({:test_finished, %{state: {:invalid, _}} = test}, state),
    do: {:noreply, update_in(state.partial, &MapSet.put(&1, state.files[test.module]))}

  def handle_cast(:max_failures_reached, state), do: {:noreply, %{state | cut_short: true}}

  def handle_cast({:test_finished, %{state: {:excluded, _}}}, state), do: {:noreply, state}

  def handle_cast({:test_finished, %{state: {:skipped, _}} = test}, state),
    do: {:noreply, update_in(state.skipped, &MapSet.put(&1, {test.module, test.name}))}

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
        if ran = state.ran[test], do: {:test, Pluck.Run.describe(ran)}, else: {:no_test, pid}
      end

    [lost([module], state) | found]
  end

  defp found({:apps, apps}, state) do
    modules =
      for app <- apps, module <- modules(app), Code.ensure_loaded?(module), do: {app, module}

    written =
      for {app, module} <- modules,
          {mfa, file, line} <- Pluck.Functions.written(module),
          do: {app, mfa, file, line}

    # One function at a time, since thousands of processes may have called each of thousands.
    {called, known} = called(for({_, mfa, _, _} <- written, do: {mfa, mfa}), %{}, state)
    {ran, _} = called(unlisted(modules, written), known, state)

    app = Mix.Project.config()[:app]
    in_no_test = for {id, mfas} <- called, not is_map_key(state.ran, id), mfa <- mfas, do: mfa
    lost = lost(Enum.map(modules, &elem(&1, 1)), state)

    [{:finished, app, state.cut_short}, lost, {:in_no_test, Enum.uniq(in_no_test)}] ++
      files(app, called, ran, state) ++ own(app, written, state)
  end

  # What a macro wrote is not in the map, but a change to its module can change the test.
  defp unlisted(modules, written) do
    listed = MapSet.new(written, &elem(&1, 1))

    for {_, module} <- modules,
        {name, arity} <- module.module_info(:functions),
        name != :module_info,
        mfa = {module, name, arity},
        mfa not in listed,
        do: {mfa, module}
  end

  # What each test file called.
  defp files(app, called, ran, state) do
    for {file, modules} <- Enum.group_by(state.files, &elem(&1, 1), &elem(&1, 0)) do
      ids = modules |> Enum.flat_map(&state.tests[&1]) |> Enum.uniq()
      {done, left} = Enum.split_with(ids, &is_map_key(state.ran, &1))
      setups = for module <- modules, do: {:setup_all, module}
      of = fn ids, from -> ids |> Enum.flat_map(&(from[&1] || [])) |> Enum.uniq() end

      {:file, app, file,
       %{
         tests: for(id <- done, do: {Pluck.Run.describe(state.ran[id]), called[id] || []}),
         setup_all: of.(setups, called),
         modules: of.(setups ++ done, ran),
         # The tests that did not run, and would with other options.
         left: Enum.reject(left, &(&1 in state.skipped)),
         partial: state.cut_short or file in state.partial
       }}
    end
  end

  # What the app's author wrote, without what sits in its test folder.
  defp own(_app, _written, %{ran: ran}) when ran == %{}, do: []

  defp own(app, written, _state) do
    for {^app, mfa, file, line} <- written,
        not String.starts_with?(Path.relative_to_cwd(file || ""), "test/"),
        do: {:written, app, mfa, file, line}
  end

  # What each test, `setup_all` and nobody (nil) called: the second of each pair, if it called the
  # first. `known` keeps who each process worked for.
  defp called(functions, known, state) do
    for {mfa, as} <- functions, reduce: {%{}, known} do
      {called, known} ->
        pids = state.session |> Pluck.Counts.read(mfa) |> Map.keys()

        known =
          Enum.reduce(pids, known, &Map.put_new_lazy(&2, &1, fn -> tests_of(&1, state) end))

        who = pids |> Enum.flat_map(&known[&1]) |> Enum.uniq()
        add = fn one, called -> Map.update(called, one, [as], &[as | &1]) end
        {Enum.reduce(who, called, add), known}
    end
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
  # so more than once worked for each of them, and nobody can tell which call was for whom. What
  # belongs to no test may belong to the `setup_all` of a test file.
  defp tests_of(pid, state) do
    named = fn name ->
      state.names |> Pluck.Names.written(pid, name) |> Enum.reject(&(&1 == []))
    end

    ways = [named.(:"$callers"), named.(:"$ancestors"), [[pid]]]

    Enum.find_value([&test_of/2, &setup_of/2], [nil], fn of ->
      Enum.find_value(ways, &worked_for(&1, of, state))
    end)
  end

  defp worked_for(way, of, state) do
    found = for who <- way, one = Enum.find_value(who, &of.(&1, state)), uniq: true, do: one
    if found != [], do: found
  end

  defp test_of(pid, state) do
    label = state.labels[pid]

    if is_map_key(state.ran, label),
      do: label,
      else: state.parents[pid] && test_of(state.parents[pid], state)
  end

  defp setup_of(pid, state) do
    if module = state.setups[pid],
      do: {:setup_all, module},
      else: state.parents[pid] && setup_of(state.parents[pid], state)
  end
end
