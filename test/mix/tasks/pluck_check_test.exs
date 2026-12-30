defmodule Mix.Tasks.Pluck.CheckTest do
  use Pluck.MadeProject, async: true

  test "the check refuses a new test with no label, and one in a second file",
       %{project: project} do
    test_file(project, "bank", "home", labeled("first"))
    test_file(project, "shop", "other_app", labeled("another app has a file of its own"))
    assert {_, 0} = mix(project, ["pluck.check", "--write-old-tests"])
    git(project, ["init", "-q"])
    git(project, ["add", "."])
    git(project, ["commit", "-qm", "before"])
    assert {_, 0} = mix(project, ["pluck.check"])

    # Sorts before the first file and holds more tests, so only its age says it is the second.
    test_file(project, "bank", "again", labeled("second") <> labeled("third"))

    test_file(project, "bank", "bare", """
    @tag topic: :money
    test "names nothing", do: :ok
    test "has no tag", do: :ok

    @tag topic: :money
    unlabeled "reads a settings file"
    test "says why", do: :ok
    """)

    # An app that runs first and does without Pluck.
    app(project, "ant", "")
    app(project, "bank", "{:ant, in_umbrella: true}, #{pluck()}", "mod: {Bank.Application, []}")

    test_file(
      project,
      "ant",
      "plain",
      """
      @tag topic: :money
      test "in an app without Pluck", do: :ok
      """,
      ""
    )

    # Once before the commit, and once in CI: a clone with no history, after `mix test`.
    before = mix(project, ["pluck.check"])
    git(project, ["add", "."])
    git(project, ["commit", "-qm", "after"])
    git(project, ["clone", "-q", "--depth", "1", "file://" <> project, project <> "_ci"])
    in_ci = mix(project <> "_ci", ["ready"])

    for {out, status} <- [before, in_ci] do
      assert status != 0
      assert out =~ ~r/bare_test\.exs:\d+ test names nothing/
      assert out =~ ~r/plain_test\.exs:\d+ test in an app without Pluck/
      assert out =~ ~r/again_test\.exs:\d+ test second\n.*Bank\.add\/2.*home_test\.exs/
      assert out =~ ~r/again_test\.exs:\d+ test third\n.*Bank\.add\/2.*home_test\.exs/
      refute out =~ "has no tag"
      refute out =~ "says why"
      refute out =~ "test first"
      refute out =~ "another app"
    end
  end

  test "a function with a default argument has one file, whichever arity its tests name",
       %{project: project} do
    fee = fn label, call ->
      """
      @tag topic: :money
      checks &Bank.#{label}
      test "#{label}", do: Bank.#{call}
      """
    end

    test_file(project, "bank", "home", fee.("fee/2", "fee(100, share: 10)"))
    assert {_, 0} = mix(project, ["pluck.check", "--write-old-tests"])
    test_file(project, "bank", "again", fee.("fee/1", "fee(100)"))

    # Each event of a function may have a file of its own.
    for event <- ["open", "other"] do
      test_file(project, "bank", event, """
      @tag topic: :money
      checks Bank.on("#{event}", _)
      test "#{event}", do: Bank.on("#{event}", 1)
      """)
    end

    # With no old test and no git, it is the file with the most of them, whatever sorts first.
    take = &"@tag topic: :money\nchecks &Bank.take/2\ntest \"#{&1}\", do: Bank.take(2, 1)\n"
    test_file(project, "bank", "one", take.("alone"))
    test_file(project, "bank", "two", take.("in two") <> take.("in two again"))

    {out, status} = mix(project, ["pluck.check"])

    assert status != 0
    assert out =~ ~r/again_test\.exs:\d+ test fee\/1\n.*home_test\.exs/
    assert out =~ ~r/one_test\.exs:\d+ test alone\n.*two_test\.exs/
    assert out =~ "Pluck refused 2:"
  end

  test "the check leaves the tests a project already had alone", %{project: project} do
    for file <- ["one", "two"] do
      test_file(project, "bank", file, """
      for n <- 1..20 do
        @tag topic: :money
        test "old \#{n}", do: :ok
      end

      #{labeled("labeled in two files")}
      """)
    end

    assert {_, 0} = mix(project, ["pluck.check", "--write-old-tests"])
    assert {_, 0} = mix(project, ["pluck.check"])

    # No date is needed, so a clone with no history will do.
    git(project, ["init", "-q"])
    git(project, ["add", "."])
    {out, status} = project |> shallow_clone() |> mix(["pluck.check"])
    assert status == 0, out
  end

  test "a file that is not committed yet is the second one, also in a clone with no history",
       %{project: project} do
    write(project, "pluck_old_tests.txt", "")
    test_file(project, "bank", "home", labeled("first"))
    git(project, ["init", "-q"])
    git(project, ["add", "."])
    clone = shallow_clone(project)

    # Both sort before the first file.
    test_file(clone, "bank", "added", labeled("in the index"))
    git(clone, ["add", "."])
    test_file(clone, "bank", "again", labeled("only on disk"))

    {out, status} = mix(clone, ["pluck.check"])
    assert status != 0
    assert out =~ ~r/added_test\.exs:\d+ test in the index\n.*home_test\.exs/
    assert out =~ ~r/again_test\.exs:\d+ test only on disk\n.*home_test\.exs/
    refute out =~ "test first"
  end

  test "every test needs a label when the project says so, and one file only with a chosen tag",
       %{project: project} do
    config = Path.join(project, "config/config.exs")
    File.write!(config, File.read!(config) <> "\nconfig :pluck, label_every_test: true\n")
    test_file(project, "bank", "old", ~s(test "old and bare", do: :ok))
    assert {_, 0} = mix(project, ["pluck.check", "--write-old-tests"])

    for name <- ["one", "two"] do
      test_file(project, "bank", name, """
      checks &Bank.add/2
      test "in file #{name}", do: Bank.add(1, 1)

      unlabeled "reads a file"
      test "says why in #{name}", do: :ok
      """)
    end

    {out, status} = mix(project, ["pluck.check"])
    assert status == 0, out

    test_file(project, "bank", "bare", ~s(test "new and bare", do: :ok))
    {out, status} = mix(project, ["pluck.check"])
    assert status != 0
    assert out =~ ~r/Pluck refused 1:\n\n.*bare_test\.exs:\d+ test new and bare\n/
  end

  test "OSS-31 S1, S2: only the full history tells which of two committed files was first",
       %{project: project} do
    write(project, "pluck_old_tests.txt", "")
    test_file(project, "bank", "home", labeled("first"))
    git(project, ["init", "-q"])
    git(project, ["add", "."])
    git(project, ["commit", "-qm", "home", "--date", "2019-01-01T12:00:00Z"])

    # Sorts before the first file.
    test_file(
      project,
      "bank",
      "again",
      labeled("second") <> ~s(@tag topic: :money\ntest "names nothing", do: :ok\n)
    )

    git(project, ["add", "."])
    clone = shallow_clone(project)

    {out, status} = mix(clone, ["pluck.check"])
    assert status != 0
    refute out =~ ~r/\.exs:\d+ test (first|second)/
    assert out =~ "Bank.add/2"
    assert out =~ "apps/bank/test/again_test.exs\n"
    assert out =~ "apps/bank/test/home_test.exs\n"
    assert out =~ "git fetch --unshallow"
    # It needs no history to see that a label is missing.
    assert out =~ ~r/again_test\.exs:\d+ test names nothing/

    git(clone, ["fetch", "-q", "--unshallow"])
    {out, status} = mix(clone, ["pluck.check"])
    assert status != 0
    assert out =~ ~r/again_test\.exs:\d+ test second\n.*Bank\.add\/2.*home_test\.exs/
    refute out =~ "test first"
  end

  # Commits what is in the index and then nothing, so that the clone's one commit is not the first.
  defp shallow_clone(project) do
    git(project, ["commit", "-qm", "before", "--date", "2020-01-01T12:00:00Z"])
    git(project, ["commit", "-qm", "after", "--allow-empty"])
    git(project, ["clone", "-q", "--depth", "1", "file://" <> project, project <> "_ci"])
    project <> "_ci"
  end
end
