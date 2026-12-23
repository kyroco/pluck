defmodule Pluck.Watch do
  @moduledoc false
  # Follows one labeled test while it runs, and fails it when a function it names was never called.

  def start(context) do
    case Pluck.labels(context) do
      [] -> :ok
      functions -> start(self(), functions)
    end
  end

  defp start(test, functions) do
    ready = make_ref()
    {watcher, monitor} = spawn_monitor(fn -> init(test, ready, functions) end)

    missing =
      receive do
        {^ready, missing} -> missing
        {:DOWN, ^monitor, _, _, why} -> raise "Pluck could not follow this test: #{inspect(why)}"
      end

    Process.demonitor(monitor, [:flush])

    ExUnit.Callbacks.on_exit(fn ->
      called = finish(watcher)
      problems = for mfa <- functions, why = problem(mfa, missing, called), do: why

      # No stack trace: it would show only Pluck, and the test's own line is printed already.
      if problems != [],
        do: reraise(ExUnit.AssertionError, [message: Enum.join(problems, "\n")], [])
    end)
  end

  defp problem(mfa, missing, called) do
    cond do
      mfa in missing ->
        "This test is labeled as checking #{Pluck.name(mfa)}, and there is no such function." <>
          instead(mfa, called)

      not is_map_key(called, mfa) ->
        "This test is labeled as checking #{Pluck.name(mfa)}, and never called it." <>
          instead(mfa, called)

      true ->
        nil
    end
  end

  # A function with a default argument has a name for each arity, and a label often has the wrong one.
  defp instead({module, function, _}, called) do
    case for {{^module, ^function, _} = mfa, true} <- called, do: Pluck.name(mfa) do
      [] -> ""
      names -> " It called #{names |> Enum.sort() |> Enum.join(" and ")}."
    end
  end

  defp init(test, ready, functions) do
    # `own` follows the test and every process it starts, so a helper that ends at once still
    # counts. `all` sees every process, for a page or a helper that a supervisor starts.
    own = :trace.session_create(:pluck_own, self(), [])
    all = :trace.session_create(:pluck_all, self(), [])

    missing =
      for {module, _, _} = mfa <- functions,
          not Code.ensure_loaded?(module) or
            Enum.any?([own, all], &(:trace.function(&1, mfa, true, [:local]) == 0)),
          do: mfa

    for {module, function, _} <- functions,
        session <- [own, all],
        do: :trace.function(session, {module, function, :_}, true, [:local])

    # `:arity` keeps the arguments, which can hold private data, out of the trace. The time stamp
    # is only how a message says it came from `own`.
    :trace.process(own, test, true, [:call, :arity, :set_on_spawn, :monotonic_timestamp])
    :trace.process(all, :all, true, [:call, :arity])
    send(test, {ready, missing})
    loop({own, all}, test, %{})
  end

  defp loop({own, all} = sessions, test, called) do
    receive do
      {:finish, from, ref} ->
        called = drain(:trace.delivered(own, :all), test, called)
        called = drain(:trace.delivered(all, :all), test, called)
        Enum.each([own, all], &:trace.session_destroy/1)
        send(from, {ref, called})

      message ->
        loop(sessions, test, note(message, test, called))
    end
  end

  defp drain(delivered, test, called) do
    receive do
      {:trace_delivered, :all, ^delivered} ->
        called

      message when elem(message, 0) != :trace_delivered ->
        drain(delivered, test, note(message, test, called))
    end
  end

  defp note({:trace_ts, _pid, :call, mfa, _at}, _test, called), do: Map.put(called, mfa, true)

  defp note({:trace, pid, :call, mfa}, test, called) do
    if pid == test or test in helped(pid), do: Map.put(called, mfa, true), else: called
  end

  @doc false
  # The processes this one says it works for, nearest first: a page or a task names the test that
  # started it. Empty once the process is gone.
  def helped(pid) do
    case Process.info(pid, :dictionary) do
      {:dictionary, notes} ->
        Keyword.get(notes, :"$callers", []) ++ Keyword.get(notes, :"$ancestors", [])

      nil ->
        []
    end
  end

  defp finish(watcher) do
    ref = make_ref()
    monitor = Process.monitor(watcher)
    send(watcher, {:finish, self(), ref})

    receive do
      {^ref, called} ->
        Process.demonitor(monitor, [:flush])
        called

      {:DOWN, ^monitor, _, _, why} ->
        raise "Pluck stopped following this test: #{inspect(why)}"
    end
  end
end
