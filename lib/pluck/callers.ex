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
    traced =
      for {{module, _, _} = mfa, match} <- traced(asked),
          Code.ensure_loaded?(module),
          :trace.function(session, mfa, match, [:local]) > 0,
          do: mfa

    if traced != [] do
      # ExUnit labels each test's process with the test's module and name.
      :trace.function(session, {Process, :set_label, 1}, [{[:"$1"], [], [{:message, :"$1"}]}], [])
      Pluck.Names.trace(session)
      :trace.process(session, :all, true, [:call, :arity, :procs])
      Pluck.Run.add([:function_exists])
    end

    {:ok,
     %{
       session: session,
       asked: asked,
       labels: %{},
       parents: %{},
       names: %{},
       helped: %{},
       calls: MapSet.new(),
       ran: %{}
     }}
  end

  defp traced({:function, {_, _, args} = label}) when is_list(args),
    do: [{Pluck.mfa(label), [{args, [], []}]}]

  defp traced({:function, mfa}), do: [{mfa, true}]

  defp traced({:apps, apps}),
    do: for(app <- apps, module <- modules(app), do: {{module, :_, :_}, true})

  defp modules(app) do
    Application.load(app)
    Application.spec(app, :modules) || []
  end

  @impl true
  def handle_info(message, state), do: {:noreply, note(message, state)}

  defp note({:trace, pid, :call, {Process, :set_label, 1}, {_module, _name} = label}, state),
    do: put_in(state.labels[pid], label)

  defp note({:trace, pid, :call, {:erlang, :put, 2}, name}, state) do
    names = Pluck.Names.note(state.names, pid, name)
    %{state | names: names, helped: Map.delete(state.helped, pid)}
  end

  defp note({:trace, pid, :call, mfa}, state) do
    helped = state.helped[pid] || Pluck.Names.helped(pid, state.names)

    # Worked out once for each process, until it writes down another name.
    state = if helped == [], do: state, else: put_in(state.helped[pid], helped)
    %{state | calls: MapSet.put(state.calls, {mfa, pid, helped})}
  end

  defp note({:trace, parent, :spawn, child, _mfa}, state),
    do: put_in(state.parents[child], parent)

  defp note(_message, state), do: state

  @impl true
  def handle_cast({:test_finished, %{state: {left_out, _}}}, state)
      when left_out in [:excluded, :skipped, :invalid],
      do: {:noreply, state}

  def handle_cast({:test_finished, test}, state),
    do: {:noreply, put_in(state.ran[{test.module, test.name}], test)}

  def handle_cast({:suite_finished, _times}, state) do
    state = drain(:trace.delivered(state.session, :all), state)
    :trace.session_destroy(state.session)

    calls =
      for {mfa, pid, helped} <- state.calls, uniq: true do
        # A process that says who it works for is believed before the one that started it.
        {Enum.find_value(helped ++ [pid], &test_of(&1, state)), mfa, pid}
      end

    Pluck.Run.add(found(state.asked, calls, state))
    {:noreply, state}
  end

  def handle_cast(_event, state), do: {:noreply, state}

  defp found({:function, _}, calls, _state) do
    for {test, _mfa, pid} <- calls,
        do: if(test, do: {:test, Pluck.Run.describe(test)}, else: {:no_test, pid})
  end

  defp found({:apps, _}, _calls, %{ran: ran}) when ran == %{}, do: []

  defp found({:apps, _}, calls, state) do
    written = fn module ->
      for {mfa, _, _} <- Pluck.Functions.written(module), into: MapSet.new(), do: mfa
    end

    written =
      calls |> Enum.map(&elem(elem(&1, 1), 0)) |> Enum.uniq() |> Map.new(&{&1, written.(&1)})

    calls = for {test, {module, _, _} = mfa, _} <- calls, mfa in written[module], do: {test, mfa}
    called = Enum.group_by(calls, &elem(&1, 0), &elem(&1, 1))

    app = Mix.Project.config()[:app]

    ran =
      for {_, test} <- state.ran,
          do: {:ran, app, Pluck.Run.describe(test), Enum.uniq(called[test] || [])}

    # What the app's author wrote, without what sits in its test folder.
    own =
      for module <- modules(app),
          Code.ensure_loaded?(module),
          {mfa, file, line} <- Pluck.Functions.written(module),
          not String.starts_with?(Path.relative_to_cwd(file || ""), "test/"),
          do: {:written, app, mfa, file, line}

    [{:in_no_test, Enum.uniq(called[nil] || [])} | ran ++ own]
  end

  defp drain(delivered, state) do
    receive do
      {:trace_delivered, :all, ^delivered} -> state
      message when elem(message, 0) == :trace -> drain(delivered, note(message, state))
    end
  end

  defp test_of(pid, state) do
    state.ran[state.labels[pid]] || (state.parents[pid] && test_of(state.parents[pid], state))
  end
end
