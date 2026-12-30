defmodule Mix.Tasks.Pluck.Check do
  @shortdoc "Checks that tests name a function, and that each function's tests share a file"
  @moduledoc """
  Checks the tests that carry a tag you choose. Each must name the function it checks, or say why it
  names none, and in each app the tests that name the same function must sit in one file.

      config :pluck, one_file_per_function: [topic: :money]

      mix pluck.check

  To have every test name a function or say why it names none, whatever its tags:

      config :pluck, label_every_test: true

  It lists the tests with `mix test --dry-run` and runs none of them.

  The tests you already have are left alone. When you turn the check on, write them down once and
  commit the file:

      mix pluck.check --write-old-tests

  A test is known by its module and name, so an old test that changes either counts as new.
  """
  use Mix.Task

  @old_tests "pluck_old_tests.txt"

  @impl true
  def run(args), do: if(Pluck.Run.inside?(), do: :ok, else: check(args))

  defp check([]) do
    covered = covered()
    old = old_tests()
    new? = &(key(&1) not in old)

    {unsure, sure} = covered |> by_function() |> Enum.split_with(&unsure?(elem(&1, 1), new?))
    refused = Enum.sort(no_label(covered, new?)) ++ Enum.sort(second_file(sure, new?))

    case refused(refused) ++ history_too_short(unsure) do
      [] -> Mix.shell().info("Tests checked: #{length(covered)}")
      problems -> Mix.raise(Enum.join(problems, "\n\n"))
    end
  end

  defp check(["--write-old-tests"]) do
    # Writing it again would forgive every test added since.
    if File.exists?(@old_tests), do: Mix.raise("#{Path.expand(@old_tests)} is already written")

    lines = for test <- covered(), uniq: true, do: key(test) <> "\n"
    File.write!(@old_tests, Enum.sort(lines))
    Mix.shell().info("Tests written to #{@old_tests}: #{length(lines)}. Commit the file.")
  end

  defp check(_args), do: Mix.raise("usage: mix pluck.check [--write-old-tests]")

  defp refused([]), do: []

  defp refused(tests),
    do: [Enum.join(["Pluck refused #{length(tests)}:" | tests], "\n\n  ")]

  # The first function is enough, since the same command helps them all.
  defp history_too_short(unsure) do
    for {{_app, mfa}, tests} <- unsure |> Enum.sort() |> Enum.take(1) do
      files = tests |> Enum.map(&"    #{Path.relative_to_cwd(&1.file)}\n") |> Enum.uniq()

      """
      Pluck can't tell which file the tests for #{Pluck.name(mfa)} belong in, because this clone has only part of the git history. They are in:

      #{Enum.sort(files)}
      Fetch the rest of the history, then run the check again:

          git fetch --unshallow

      In GitHub Actions, set fetch-depth: 0 on actions/checkout.\
      """
    end
  end

  defp no_label(covered, new?) do
    for test <- covered, test.labels == [], test.reason == nil, new?.(test) do
      "#{Pluck.Run.where(test)}\n    names no function. Put `checks &Module.function/arity` on the line above it, or `unlabeled \"why\"` if there is none to name."
    end
  end

  defp by_function(covered) do
    covered
    |> Enum.filter(& &1.chosen)
    |> Enum.flat_map(fn test -> for mfa <- test.functions, do: {{test.app, mfa}, test} end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  defp second_file(by_function, new?) do
    for {{_app, mfa}, tests} <- by_function,
        home = home(tests, new?),
        test <- tests,
        test.file != home,
        new?.(test) do
      "#{Pluck.Run.where(test)}\n    checks #{Pluck.name(mfa)}, whose tests are in #{Path.relative_to_cwd(home)}. It belongs there."
    end
  end

  defp covered do
    if Pluck.Listing.chosen() == [] and not Pluck.Listing.label_every_test?() do
      Mix.raise(
        "say which tests to check, such as: config :pluck, label_every_test: true, or: " <>
          "config :pluck, one_file_per_function: [topic: :money]"
      )
    end

    case Pluck.Run.collect(Pluck.Listing, ["--dry-run"], :chosen) do
      {0, tests} -> tests
      {_status, _tests} -> Mix.raise("the tests could not be listed, see above")
    end
  end

  defp old_tests do
    case File.read(@old_tests) do
      {:ok, text} ->
        text |> String.split("\n", trim: true) |> MapSet.new()

      {:error, _} ->
        Mix.raise(
          "there is no #{Path.expand(@old_tests)}. Run `mix pluck.check --write-old-tests` once, " <>
            "so the tests you already have are left alone, and commit it"
        )
    end
  end

  defp key(test), do: "#{inspect(test.module)} #{test.name}"

  # The file that had a test for the function first: one with an old test, then the earliest as git
  # remembers it. Without git's answer it is the file with the most of them.
  defp home(tests, new?) do
    case may_be_home(tests, new?) do
      [{file, _tests}] ->
        file

      files ->
        files
        |> Enum.min_by(fn {file, tests} ->
          written = Enum.map(tests, &written_at(file, &1.line))
          {Enum.min(written), -length(tests), file}
        end)
        |> elem(0)
    end
  end

  # The files with an old test, or all of them when none has one.
  defp may_be_home(tests, new?) do
    files = Enum.group_by(tests, & &1.file)

    case Enum.reject(files, fn {_file, tests} -> Enum.all?(tests, new?) end) do
      [] -> Enum.to_list(files)
      with_old_test -> with_old_test
    end
  end

  # Whether a new test could be refused by a wrong date. A shallow clone gives every older line the
  # date of its oldest commit. A line that is not committed yet is the latest, whatever the others are.
  defp unsure?(tests, new?) do
    files = may_be_home(tests, new?)

    length(files) > 1 and Enum.any?(tests, new?) and shallow?(hd(tests).file) and
      Enum.count(files, fn {file, tests} -> Enum.any?(tests, &committed?(file, &1.line)) end) > 1
  end

  defp shallow?(file), do: git(file, ["rev-parse", "--is-shallow-repository"]) =~ ~r/^true$/m

  # Git gives a line that is not committed yet a commit of zeros.
  defp committed?(file, line) do
    said = blame(file, line)
    said != "" and not (said =~ ~r/^0+ /m)
  end

  defp written_at(file, line) do
    case Regex.run(~r/^author-time (\d+)$/m, blame(file, line)) do
      [_, time] -> String.to_integer(time)
      # Later than any time, since an atom sorts after every number.
      nil -> :unknown
    end
  end

  defp blame(file, line),
    do: git(file, ["blame", "--porcelain", "-L", "#{line},#{line}", "--", file])

  # What git says, or nothing when it can't.
  defp git(file, args) do
    # In a git hook, GIT_DIR would make git take the test's folder for the top of the repository.
    opts = [cd: Path.dirname(file), env: [{"GIT_DIR", nil}], stderr_to_stdout: true]

    with git when git != nil <- System.find_executable("git"),
         {out, 0} <- System.cmd(git, args, opts) do
      out
    else
      _ -> ""
    end
  end
end
