defmodule Pluck.Names do
  @moduledoc false
  # A page or a task writes down who it works for before it does anything else, under `$callers` and
  # `$ancestors`. The VM reports that as it happens, since the process may be gone by the time
  # anyone could ask it.

  @names [:"$callers", :"$ancestors"]

  def trace(session) do
    named = for name <- @names, do: {:"=:=", :"$1", {:const, name}}
    match = [{[:"$1", :"$2"], [List.to_tuple([:orelse | named])], [{:message, {{:"$1", :"$2"}}}]}]
    :trace.function(session, {:erlang, :put, 2}, match, [:local])
  end

  def note(noted, pid, {name, who}),
    do: Map.update(noted, pid, %{name => who}, &Map.put(&1, name, who))

  # The processes this one says it works for, nearest first. One that wrote down its ancestors
  # started while Pluck watched, so all it wrote is known. An older one still has to be asked.
  def helped(pid, noted) do
    known = Map.get(noted, pid, %{})
    known = if is_map_key(known, :"$ancestors"), do: known, else: Map.merge(asked(pid), known)
    Map.get(known, :"$callers", []) ++ Map.get(known, :"$ancestors", [])
  end

  defp asked(pid) do
    case Process.info(pid, :dictionary) do
      {:dictionary, notes} -> notes |> Keyword.take(@names) |> Map.new()
      nil -> %{}
    end
  end
end
