defmodule Pluck.Counts do
  @moduledoc false
  # Each call that Pluck follows sends it a message, which costs next to nothing until there are
  # more than one process can read. So it looks every so often how many are waiting. When it falls
  # behind, the function it is reading about is busy: from then on the VM counts how often each
  # process called it, and keeps the counts of those that have ended.

  @look_every 200
  @behind 2_000

  # For the process that reads the messages. It goes before the tests, or on a machine they keep
  # busy it would fall further behind the more they call.
  def keep_up do
    Process.flag(:priority, :high)
    Process.flag(:message_queue_data, :off_heap)
  end

  def behind?(heard) do
    rem(heard, @look_every) == 0 and
      self() |> Process.info(:message_queue_len) |> elem(1) > @behind
  end

  # From the first call on, for every module that is loaded from now on.
  def trace_new_code(session), do: trace(session, :on_load)

  # Loading a module again ends its counts and drops this mark, which reports nothing itself.
  def mark(session, module),
    do: :trace.function(session, {module, :module_info, 0}, [{[], [false], []}], [:local])

  def loaded_again?(session, module),
    do: :trace.info(session, {module, :module_info, 0}, :traced) == {:traced, false}

  def trace(session, mfa), do: :trace.function(session, mfa, true, [:call_count, :call_time])

  # Loading a module again ends its counts.
  def on?(session, mfa), do: :trace.info(session, mfa, :call_count) != {:call_count, false}

  # The calls by process. The VM stops for a moment to answer that, and not for the total, so the
  # total is asked first.
  def read(session, mfa) do
    with {:call_count, count} when is_integer(count) and count > 0 <-
           :trace.info(session, mfa, :call_count),
         {:call_time, counts} when is_list(counts) <- :trace.info(session, mfa, :call_time) do
      Map.new(counts, &{elem(&1, 0), elem(&1, 1)})
    else
      _nobody_called_or_nobody_counts -> %{}
    end
  end
end
