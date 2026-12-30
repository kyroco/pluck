defmodule Mix.Tasks.Pluck.Itall do
  @shortdoc "Runs tests and maps every function to the tests that call it"
  @moduledoc """
  Runs tests and maps every function of the app, private ones included, to the tests that call it.

      mix pluck.itall
      mix pluck.itall test/shop --include slow

  It prints what is worth a look: the functions that no test in the run calls, and the tests that
  run exactly the same functions. The whole map goes to a file in the build folder, with one
  function and one test on each line, so it can be searched for either.

  The map is kept between runs, for `mix pluck.callers` to answer from. Everything after the command
  goes to `mix test`, and a run of some test files changes only their part of the map. In an
  umbrella it prints the functions of the apps whose tests ran, and the map keeps the calls into
  every app. Functions that a macro wrote are left out.
  """
  use Mix.Task
  import Pluck.Report

  # How many entries of each list are printed. The file has them all.
  @shown 10
  @groups 5

  @impl true
  def run(args), do: Pluck.Run.in_test_env(args, "pluck.itall", fn -> map(args) end)

  defp map(args) do
    now = Pluck.Fingerprint.now()
    {status, found} = Pluck.Saved.run(args, now)

    # The functions of the apps whose tests ran. What those call in other apps would drown them.
    written =
      for {:written, app, mfa, file, line} <- found, uniq: true, do: {app, mfa, file, line}

    home = Map.new(written, fn {app, mfa, _, _} -> {mfa, app} end)

    tests =
      for {:file, app, _, %{tests: tests}} <- found,
          {test, functions} <- tests,
          do: {test, app, Enum.filter(functions, &is_map_key(home, &1))}

    if tests == [], do: Mix.raise("no test ran, so there is nothing to map")
    tests = Enum.sort_by(tests, fn {test, _, _} -> {test.file, test.line, test.name} end)

    callers =
      for({test, _, mfas} <- tests, mfa <- mfas, do: {mfa, test})
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    lost = Pluck.Run.lost(found)
    in_no_test = for {:in_no_test, mfas} <- found, mfa <- mfas, into: MapSet.new(), do: mfa

    uncalled =
      for {_, mfa, file, line} <- Enum.sort(written),
          not is_map_key(callers, mfa),
          do: uncalled(mfa, file, line, in_no_test, lost)

    same = same(tests, home, callers)

    file = Path.join(Mix.Project.build_path(), "pluck_itall.txt")
    File.write!(file, whole(Pluck.Saved.read(now), now, uncalled, same))

    Mix.shell().info([
      "\nPluck mapped #{count(written, "function")} and #{count(tests, "test")}.\n",
      section(uncalled_heading(uncalled), uncalled, @shown),
      section(same_heading(same), Enum.map(same, &group(&1, @groups)), @groups),
      "\nThe whole map, with one function and one test on each line: #{Path.relative_to_cwd(file)}"
    ])

    Pluck.Run.report_lost(found)

    if status != 0, do: exit({:shutdown, status})
  end

  defp uncalled({module, _, _} = mfa, file, line, in_no_test, lost) do
    where = if file, do: "#{Path.relative_to_cwd(file)}:#{line} "

    note =
      cond do
        module in lost -> " (maybe called: a test loaded its module again)"
        mfa in in_no_test -> " (called, but by no one test, as in a setup_all)"
        true -> ""
      end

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

  # The calls are those of the saved map, so also of the tests that this run left out.
  defp whole(saved, now, uncalled, same) do
    calls =
      for {_, line} <- saved, {name, functions} <- line["tests"], function <- functions do
        labeled = if Pluck.Saved.labeled?(line, name, function), do: " (labeled)"
        "#{function}  #{Pluck.Saved.where(line, name, now)}#{labeled}"
      end

    setups =
      for {file, line} <- saved,
          function <- line["setup_all"],
          do: "#{function}  #{Pluck.Saved.shown(file, now)} setup_all"

    [
      section("Each function, and a test that calls it", Enum.sort(calls ++ setups), :all),
      section(uncalled_heading(uncalled), uncalled, :all),
      section(same_heading(same), Enum.map(same, &group(&1, :all)), :all)
    ]
  end

  defp uncalled_heading(uncalled),
    do: "Functions that no test in this run calls: #{length(uncalled)}"

  defp same_heading(same) do
    tests = same |> Enum.map(&length(elem(&1, 1))) |> Enum.sum()

    "Tests that run exactly the same functions: #{tests}, in #{count(same, "group")}. They may " <>
      "repeat each other or check different things, so read them before you change one"
  end
end
