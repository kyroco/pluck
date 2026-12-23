defmodule Pluck.Callers do
  @moduledoc false
  # An ExUnit formatter that notes which tests call one function. No test has to know about it, so
  # it follows every process: which test each one is, who started it, and who it says it works for.
  use GenServer

  @impl true
  def init(_opts) do
    Pluck.Run.add([:started])
    {:ok, {module, _, _} = mfa} = Pluck.parse(Pluck.Run.given())
    session = :trace.session_create(:pluck_callers, self(), [])

    # An app that does not have the function cannot call it, so its tests run untouched.
    if Code.ensure_loaded?(module) and :trace.function(session, mfa, true, [:local]) > 0 do
      # ExUnit labels each test's process with the test's module and name.
      :trace.function(session, {Process, :set_label, 1}, [{[:"$1"], [], [{:message, :"$1"}]}], [])
      :trace.process(session, :all, true, [:call, :arity, :procs])
      Pluck.Run.add([:function_exists])
    end

    {:ok, %{session: session, mfa: mfa, labels: %{}, parents: %{}, calls: MapSet.new(), ran: %{}}}
  end

  @impl true
  def handle_info(message, state), do: {:noreply, note(message, state)}

  defp note({:trace, pid, :call, {Process, :set_label, 1}, {_module, _name} = label}, state),
    do: put_in(state.labels[pid], label)

  defp note({:trace, pid, :call, mfa}, %{mfa: mfa} = state),
    do: %{state | calls: MapSet.put(state.calls, {pid, Pluck.Watch.helped(pid)})}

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

    found =
      for {pid, helped} <- state.calls, uniq: true do
        # A process that says who it works for is believed before the one that started it.
        test = Enum.find_value(helped ++ [pid], &test_of(&1, state))
        if test, do: {:test, Pluck.Run.describe(test)}, else: {:no_test, pid}
      end

    Pluck.Run.add(found)
    {:noreply, state}
  end

  def handle_cast(_event, state), do: {:noreply, state}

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
