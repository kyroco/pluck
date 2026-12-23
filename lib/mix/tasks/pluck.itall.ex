defmodule Mix.Tasks.Pluck.Itall do
  @shortdoc "Runs tests and maps every function to the tests that call it"
  @moduledoc """
  Runs tests and maps every function of the app, private ones included, to the tests that call it.

      mix pluck.itall
      mix pluck.itall test/shop --include slow

  It prints what is worth a look: the functions that no test in the run calls, and the tests that
  run exactly the same functions. The whole map goes to a file in the build folder, with one
  function and one test on each line, so it can be searched for either.

  Everything after the command goes to `mix test`. In an umbrella it maps the apps whose tests ran,
  and counts a call from one app's tests into another. Functions that a macro wrote are left out.
  """
  use Mix.Task

  # How many entries of each list are printed. The file has them all.
  @shown 10
  @groups 5

  @impl true
  def run(args) do
    apps = Map.keys(Mix.Project.apps_paths() || %{Mix.Project.config()[:app] => "."})
    args = args ++ ["--formatter", "ExUnit.CLIFormatter"]
    {status, found} = Pluck.Run.collect(Pluck.Callers, args, {:apps, apps})

    # The functions of the apps whose tests ran. What those call in other apps would drown them.
    written =
      for {:written, app, mfa, file, line} <- found, uniq: true, do: {app, mfa, file, line}

    home = Map.new(written, fn {app, mfa, _, _} -> {mfa, app} end)

    tests =
      for {:ran, app, test, functions} <- found,
          do: {test, app, Enum.filter(functions, &is_map_key(home, &1))}

    if tests == [], do: Mix.raise("no test ran, so there is nothing to map")
    tests = Enum.sort_by(tests, fn {test, _, _} -> {test.file, test.line, test.name} end)

    callers =
      for({test, _, mfas} <- tests, mfa <- mfas, do: {mfa, test})
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    in_no_test = for {:in_no_test, mfas} <- found, mfa <- mfas, into: MapSet.new(), do: mfa

    uncalled =
      for {_, mfa, file, line} <- Enum.sort(written),
          not is_map_key(callers, mfa),
          do: uncalled(mfa, file, line, in_no_test)

    same = same(tests, home, callers)

    file = Path.join(Mix.Project.build_path(), "pluck_itall.txt")
    File.mkdir_p!(Path.dirname(file))
    File.write!(file, whole(callers, uncalled, same))

    Mix.shell().info([
      "\nPluck mapped #{count(written, "function")} and #{count(tests, "test")}.\n",
      section(uncalled_heading(uncalled), uncalled, @shown),
      section(same_heading(same), Enum.map(same, &group(&1, @groups)), @groups),
      "\nThe whole map, with one function and one test on each line: #{Path.relative_to_cwd(file)}"
    ])

    if status != 0, do: exit({:shutdown, status})
  end

  defp uncalled(mfa, file, line, in_no_test) do
    where = if file, do: "#{Path.relative_to_cwd(file)}:#{line} "
    note = if mfa in in_no_test, do: " (called, but by no one test, as in a setup_all)"
    "#{where}#{Pluck.name(mfa)}#{note}"
  end

  # Tests of one app that run the same functions of that app. The more they share, the more of the
  # same path they walk, so those come first. Each group is named by its least common functions,
  # which say the most about it.
  defp same(tests, home, callers) do
    tests
    |> Enum.group_by(
      fn {_, app, mfas} -> mfas |> Enum.filter(&(home[&1] == app)) |> Enum.sort() end,
      fn {test, _, _} -> test end
    )
    |> Enum.filter(fn {functions, tests} -> functions != [] and length(tests) > 1 end)
    |> Enum.sort_by(fn {functions, tests} -> {-length(functions), -length(tests), functions} end)
    |> Enum.map(fn {functions, tests} ->
      {Enum.sort_by(functions, &{length(callers[&1]), &1}), tests}
    end)
  end

  defp group({functions, tests}, shown) do
    names = functions |> Enum.take(3) |> Enum.map_join(", ", &Pluck.name/1)
    more = length(functions) - 3
    names = if more > 0, do: "#{names} and #{more} more", else: names
    lines = Enum.map(tests, &"    #{Pluck.Run.where(&1)}")
    Enum.join(["#{length(tests)} tests run #{names}" | cut(lines, shown, "    ")], "\n")
  end

  defp whole(callers, uncalled, same) do
    calls =
      for {mfa, tests} <- Enum.sort(callers), test <- tests do
        "#{Pluck.name(mfa)}  #{Pluck.Run.where(test)}#{if labeled?(test, mfa), do: " (labeled)"}"
      end

    [
      section("Each function, and a test that calls it", calls, :all),
      section(uncalled_heading(uncalled), uncalled, :all),
      section(same_heading(same), Enum.map(same, &group(&1, :all)), :all)
    ]
  end

  defp labeled?(test, mfa), do: Enum.any?(test.functions, &(Pluck.mfa(&1) == mfa))

  defp uncalled_heading(uncalled),
    do: "Functions that no test in this run calls: #{length(uncalled)}"

  defp same_heading(same) do
    tests = same |> Enum.map(&length(elem(&1, 1))) |> Enum.sum()

    "Tests that run exactly the same functions: #{tests}, in #{count(same, "group")}. They may " <>
      "repeat each other or check different things, so read them before you change one"
  end

  defp section(_heading, [], _shown), do: ""

  defp section(heading, entries, shown),
    do: Enum.map(["\n#{heading}" | cut(Enum.map(entries, &"  #{&1}"), shown, "  ")], &[&1, "\n"])

  defp cut(lines, :all, _indent), do: lines

  defp cut(lines, shown, indent) do
    case length(lines) - shown do
      more when more > 0 ->
        Enum.take(lines, shown) ++ ["#{indent}and #{more} more, in the file below"]

      _ ->
        lines
    end
  end

  defp count([_], noun), do: "1 #{noun}"
  defp count(list, noun), do: "#{length(list)} #{noun}s"
end
