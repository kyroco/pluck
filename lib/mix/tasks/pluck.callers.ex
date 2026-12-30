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

  @impl true
  def run([function | args]) do
    mfa =
      case Pluck.parse(function) do
        {:ok, mfa} -> mfa
        :error -> usage()
      end

    Pluck.Run.in_test_env([function | args], "pluck.callers", fn ->
      now = if args == [] and not is_list(elem(mfa, 2)), do: Fingerprint.now()

      cond do
        now && Fingerprint.maps?(mfa, now) -> from_map(mfa, now)
        now && Fingerprint.gone?(mfa, now) -> gone(mfa)
        true -> from_run(mfa, args)
      end
    end)
  end

  def run([]), do: usage()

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
    saved = Saved.here(now)
    prints = Fingerprint.of(Map.values(saved), now)

    stale =
      for {file, line} <- saved, calls?(line, name), prints[file] != line["fingerprint"], do: file

    if saved == %{} or stale != [] do
      {status, _found} = stale |> Enum.map(&Saved.shown(&1, now)) |> Saved.run(now)
      now = Fingerprint.now()
      saved = Saved.here(now)
      if saved == %{}, do: Mix.raise("no test ran, so nobody knows what calls #{name}")
      answer(mfa, saved, Fingerprint.of(Map.values(saved), now), now)
      if status != 0, do: exit({:shutdown, status})
    else
      answer(mfa, saved, prints, now)
    end
  end

  defp calls?(line, name),
    do: name in line["setup_all"] or Enum.any?(line["tests"], fn {_, calls} -> name in calls end)

  defp answer({module, _, _} = mfa, saved, prints, now) do
    name = Pluck.name(mfa)

    tests =
      for {file, line} <- saved, {test, functions} <- line["tests"], name in functions do
        labeled = if Saved.labeled?(line, test, name), do: " (labeled)"
        {{file, line["lines"][test], test}, "  #{Saved.where(line, test, now)}#{labeled}"}
      end

    setups =
      for {file, line} <- saved, name in line["setup_all"], do: "  #{Saved.shown(file, now)}"

    {mine, others} =
      saved
      |> Enum.reject(fn {file, line} -> prints[file] == line["fingerprint"] end)
      |> Enum.split_with(fn {_, line} -> calls?(line, name) end)

    # A line without a fingerprint holds a part of its file.
    {parts, others} = Enum.split_with(others, fn {_, line} -> line["fingerprint"] == "" end)

    {code, changed} =
      Enum.split_with(others, fn {file, line} ->
        Fingerprint.same_file?(prints[file], line["fingerprint"])
      end)

    [changed, code, parts] =
      for group <- [changed, code, parts], do: Enum.map(group, &elem(&1, 0))

    unknown = parts ++ (Saved.tests_here(now) -- Map.keys(saved))

    doubts =
      [
        still_old(for({file, _} <- mine, do: Saved.shown(file, now))),
        may_call(changed, {@changed, @changed}, length(changed), now),
        may_call(unknown, {"is not in the map yet", "are not in the map yet"}, @shown, now),
        may_call(code, {@ran_changed, @ran_changed}, @shown, now)
      ]
      |> Enum.reject(&is_nil/1)

    lines = tests |> Enum.sort() |> Enum.map(&elem(&1, 1))
    calls = if length(lines) == 1, do: "test calls", else: "tests call"
    current = if doubts == [], do: " The map is current."
    setups = if setups != [], do: ["\nCalled in the setup_all of:" | setups], else: []

    hint =
      "`mix pluck.itall` with the names of those files, or with none for all, brings the map up to date."

    doubts = if doubts != [], do: Enum.map(doubts ++ [hint], &"\n#{&1}"), else: []

    ["\n#{length(lines)} #{calls} #{name}.#{current}" | lines ++ setups ++ doubts]
    |> Enum.join("\n")
    |> Mix.shell().info()

    if Enum.any?(saved, fn {_, line} -> Pluck.name(module) in (line["lost"] || []) end),
      do: Pluck.Run.report_lost([{:lost, [module]}])
  end

  defp still_old([]), do: nil

  defp still_old(files) do
    "Not every test ran in these, or they changed meanwhile, so more tests may call it: " <>
      "#{Enum.join(files, ", ")}."
  end

  defp may_call([], _why, _shown, _now), do: nil

  defp may_call(files, {one, many}, shown, now) do
    files = files |> Enum.map(&Saved.shown(&1, now)) |> Enum.sort()
    named = files |> Enum.take(shown) |> Enum.join(", ")
    more = if length(files) > shown, do: " and #{length(files) - shown} more"
    why = if length(files) == 1, do: "file #{one}", else: "files #{many}"
    "#{length(files)} other test #{why} and may call it too: #{named}#{more}."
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
