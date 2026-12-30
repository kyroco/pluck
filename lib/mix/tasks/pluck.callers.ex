defmodule Mix.Tasks.Pluck.Callers do
  @shortdoc "Runs tests and lists those that call a function"
  @moduledoc """
  Lists the tests that call a function, labeled or not.

      mix pluck.callers "Shop.Cart.total/1"

  It answers from the map that `mix pluck.itall` saves. It runs only the test files that call the
  function and are out of date: the file changed, or the project's code that it ran did. With no
  map yet it runs all the tests, and saves one.

  The map holds functions and not the values they were called with, so these run the tests each
  time:

      mix pluck.callers "Shop.Cart.total/1" test/shop/cart_test.exs --include slow
      mix pluck.callers 'ShopWeb.CartLive.handle_event("add", _, _)'

  Everything after the function goes to `mix test`, so any set of tests can be searched. A test
  that `mix test` leaves out is not run, and so is not listed.
  """
  use Mix.Task
  alias Pluck.{Fingerprint, Saved}

  # How many files are named when they may be many. Those that changed are all named.
  @shown 10
  @changed "changed since the map was saved"
  @ran_changed "ran code that changed since the map was saved"
  @hint "\n`mix pluck.itall` with the names of those files, or with none for all, brings the map " <>
          "up to date."

  @impl true
  def run([function | args]) do
    mfa =
      case Pluck.parse(function) do
        {:ok, mfa} -> mfa
        :error -> usage()
      end

    Pluck.Run.in_test_env([function | args], "pluck.callers", fn ->
      if args == [] and not is_list(elem(mfa, 2)),
        do: without_running(mfa, Fingerprint.now()),
        else: from_run(mfa, args)
    end)
  end

  def run([]), do: usage()

  defp without_running(mfa, now) do
    cond do
      Fingerprint.maps?(mfa, now) -> from_map(mfa, now)
      Fingerprint.gone?(mfa, now) -> gone(mfa)
      true -> from_run(mfa, [])
    end
  end

  defp from_run(mfa, args) do
    args = args ++ ["--formatter", "ExUnit.CLIFormatter"]
    {status, found} = Pluck.Run.collect(Pluck.Callers, args, {:function, mfa})

    if :function_exists not in found, do: gone(mfa)
    report(mfa, for({:test, test} <- found, do: test))
    report_no_test(Enum.count(found, &match?({:no_test, _}, &1)))
    Pluck.Run.report_lost(found)
    if status != 0, do: exit({:shutdown, status})
  end

  @spec gone(tuple()) :: no_return()
  defp gone(mfa),
    do: Mix.raise("no app in this run has a function #{Pluck.name(Pluck.mfa(mfa))}")

  defp from_map(mfa, now) do
    name = Pluck.name(mfa)
    saved = saved(now)
    prints = Fingerprint.of(Map.values(saved), now)

    stale =
      for {file, line} <- saved, calls?(line, name), prints[file] != line["fingerprint"], do: file

    if saved == %{} or stale != [] do
      status = if stale == [], do: elem(Saved.run([], now), 0), else: Saved.run_files(stale, now)
      now = Fingerprint.now()
      saved = saved(now)
      if saved == %{}, do: Mix.raise("no test ran, so nobody knows what calls #{name}")
      answer(mfa, saved, Fingerprint.of(Map.values(saved), now), now)
      if status != 0, do: exit({:shutdown, status})
    else
      answer(mfa, saved, prints, now)
    end
  end

  defp saved(now), do: Map.filter(Saved.read(now), fn {file, _} -> Saved.here?(file, now) end)

  defp calls?(line, name),
    do: name in line["setup_all"] or Enum.any?(line["tests"], fn {_, calls} -> name in calls end)

  defp answer({module, _, _} = mfa, saved, prints, now) do
    name = Pluck.name(mfa)
    tests = tests(name, saved, now)
    doubts = elsewhere(name, now) ++ doubts(name, saved, prints, now)
    calls = if length(tests) == 1, do: "test calls", else: "tests call"
    whose = if now.root != File.cwd!(), do: " for this app's tests"
    current = if doubts == [], do: " The map is current#{whose}."

    [
      "\n#{length(tests)} #{calls} #{name}.#{current}"
      | tests ++ setups(name, saved, now) ++ doubts
    ]
    |> Enum.join("\n")
    |> Mix.shell().info()

    if Enum.any?(saved, fn {_, line} -> Pluck.name(module) in (line["lost"] || []) end),
      do: Pluck.Run.report_lost([{:lost, [module]}])
  end

  defp tests(name, saved, now) do
    for {file, line} <- saved, {test, functions} <- line["tests"], name in functions do
      labeled = if Saved.labeled?(line, test, name), do: " (labeled)"
      {{file, line["lines"][test], test}, "  #{Saved.where(line, test, now)}#{labeled}"}
    end
    |> Enum.sort()
    |> Enum.map(&elem(&1, 1))
  end

  defp setups(name, saved, now) do
    files =
      for {file, line} <- saved, name in line["setup_all"], do: "  #{Saved.shown(file, now)}"

    if files == [], do: [], else: ["\nCalled in the setup_all of:" | files]
  end

  # Why the answer may be wrong. A line without a fingerprint holds a part of its file.
  defp doubts(name, saved, prints, now) do
    groups =
      saved
      |> Enum.reject(fn {file, line} -> prints[file] == line["fingerprint"] end)
      |> Enum.group_by(
        fn {file, line} ->
          cond do
            calls?(line, name) -> :mine
            line["fingerprint"] == "" -> :part
            Fingerprint.same_file?(prints[file], line["fingerprint"]) -> :code
            true -> :changed
          end
        end,
        fn {file, _} -> Saved.shown(file, now) end
      )

    [mine, part, code, changed] =
      for group <- [:mine, :part, :code, :changed], do: groups[group] || []

    new =
      for file <- Saved.tests_here(now), not is_map_key(saved, file), do: Saved.shown(file, now)

    doubts =
      still_old(mine) ++
        may_call(changed, {@changed, @changed}, length(changed)) ++
        may_call(part ++ new, {"is not in the map yet", "are not in the map yet"}, @shown) ++
        may_call(code, {@ran_changed, @ran_changed}, @shown)

    if doubts == [], do: [], else: doubts ++ [@hint]
  end

  # From inside one app of an umbrella.
  defp elsewhere(name, now) do
    lines = if now.root == File.cwd!(), do: [], else: Saved.read(now)
    saved = for {file, line} <- lines, calls?(line, name), do: file

    case Enum.reject(saved, &Saved.here?(&1, now)) do
      [] ->
        []

      files ->
        count = if length(files) == 1, do: "1 test file", else: "#{length(files)} test files"

        [
          "\nBy the saved map, #{count} outside this app called it too: #{first(files, @shown)}. To " <>
            "check that, run this from the top of the umbrella."
        ]
    end
  end

  defp still_old([]), do: []

  defp still_old(files) do
    [
      "\nNot every test ran in these, or they changed meanwhile, so more tests may call it: " <>
        "#{Enum.join(files, ", ")}. A test that `mix test` leaves out needs its option, such as " <>
        "`mix pluck.itall --include slow`."
    ]
  end

  defp may_call([], _why, _shown), do: []

  defp may_call(files, {one, many}, shown) do
    why = if length(files) == 1, do: "file #{one}", else: "files #{many}"
    ["\n#{length(files)} other test #{why} and may call it too: #{first(files, shown)}."]
  end

  defp first(files, shown) do
    more = if length(files) > shown, do: " and #{length(files) - shown} more"
    "#{files |> Enum.sort() |> Enum.take(shown) |> Enum.join(", ")}#{more}"
  end

  defp report(mfa, tests) do
    lines =
      for test <- Enum.sort_by(tests, &{&1.file, &1.line, &1.name}) do
        "  #{Pluck.Run.where(test)}#{if mfa in test.labels, do: " (labeled)"}"
      end

    heading = "\nTests that call #{Pluck.name(mfa)}: #{length(lines)}"
    Mix.shell().info(Enum.join([heading | lines], "\n"))
  end

  defp report_no_test(0), do: :ok

  defp report_no_test(count) do
    Mix.shell().info(
      "\nProcesses that called it and belong to no one test, such as a setup_all or a server " <>
        "that outlives the tests: #{count}"
    )
  end

  @spec usage() :: no_return()
  defp usage,
    do: Mix.raise(~s(usage: mix pluck.callers "Module.function/arity" [mix test options]))
end
