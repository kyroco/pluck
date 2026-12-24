defmodule Pluck.Report do
  @moduledoc false
  # Lists that are cut short on the screen and whole in a file of the build folder.

  def section(_heading, [], _shown), do: ""

  def section(heading, entries, shown),
    do: Enum.map(["\n#{heading}" | cut(Enum.map(entries, &"  #{&1}"), shown, "  ")], &[&1, "\n"])

  def cut(lines, :all, _indent), do: lines

  def cut(lines, shown, indent) do
    case length(lines) - shown do
      more when more > 0 ->
        Enum.take(lines, shown) ++ ["#{indent}and #{more} more, in the file below"]

      _ ->
        lines
    end
  end

  def count([_], noun), do: "1 #{noun}"
  def count(list, noun), do: "#{length(list)} #{noun}s"
end
