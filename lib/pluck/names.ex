defmodule Pluck.Names do
  @moduledoc false
  # A page or a task writes down who it works for before it does anything else, under `$callers` and
  # `$ancestors`. The VM reports that as it happens, since the process may be gone by the time
  # anyone could ask it. A server can write down another name later, so each process has a list.

  @names [:"$callers", :"$ancestors"]

  # Reports every name from now on, and returns those that were written down before.
  def trace(session) do
    named = for name <- @names, do: {:"=:=", :"$1", {:const, name}}
    match = [{[:"$1", :"$2"], [List.to_tuple([:orelse | named])], [{:message, {{:"$1", :"$2"}}}]}]
    :trace.function(session, {:erlang, :put, 2}, match, [:local])

    for pid <- Process.list(),
        {:dictionary, notes} <- [Process.info(pid, :dictionary)],
        name <- Keyword.take(notes, @names),
        reduce: %{},
        do: (names -> note(names, pid, name))
  end

  def note(names, pid, {name, who}) do
    who = List.wrap(who)
    Map.update(names, pid, %{name => [who]}, &add(&1, name, who))
  end

  defp add(known, name, who), do: Map.update(known, name, [who], &Enum.uniq([who | &1]))

  # Each list of names the process wrote down under `name`, nearest first within a list.
  def written(names, pid, name), do: get_in(names, [pid, name]) || []

  # Who the process works for now, and everyone it ever worked for.
  def now(names, pid), do: Enum.flat_map(@names, &(names |> written(pid, &1) |> List.first([])))

  def ever(names, pid), do: Enum.flat_map(@names, &(names |> written(pid, &1) |> Enum.concat()))

  # Without the processes that have ended and worked for none of `known`, the tests and what they
  # started, nor for a process that did or that is still there and may turn out to be a test.
  def forget(names, known) do
    Map.filter(names, fn {pid, _} ->
      Process.alive?(pid) or
        Enum.any?(ever(names, pid), fn one ->
          is_map_key(known, one) or (is_pid(one) and node(one) == node() and Process.alive?(one)) or
            Enum.any?(ever(names, one), &is_map_key(known, &1))
        end)
    end)
  end
end
