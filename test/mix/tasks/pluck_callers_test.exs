defmodule Mix.Tasks.Pluck.CallersTest do
  use Pluck.MadeProject, async: true

  test "the callers of a function are listed, and no other test", %{project: project} do
    plain = fn app, file, tests -> test_file(project, app, file, tests, "") end

    for n <- 1..4 do
      plain.("bank", "callers#{n}", """
      setup context do
        if context[:in_setup], do: Bank.add(1, 1)
        :ok
      end

      @tag :in_setup
      test "setup #{n}", do: :ok
      test "itself #{n}", do: Bank.add(1, 1)
      test "task #{n}", do: Task.await(Task.async(fn -> Bank.add(1, 1) end))
      test "supervised #{n}", do: start_supervised!({Agent, fn -> Bank.add(1, 1) end})
      test "background #{n}", do: Bank.in_background(fn -> Bank.add(1, 1) end)
      test "neither #{n}", do: Process.sleep(20)
      """)
    end

    plain.("shop", "callers", """
    test "through the shop", do: Shop.total([1])
    test "not at all", do: :ok
    """)

    {out, status} = mix(project, ["pluck.callers", "Bank.add/2"])

    listed = for [_, name] <- Regex.scan(~r/_test\.exs:\d+ test (.+)$/m, out), do: name

    expected =
      for(
        n <- 1..4,
        kind <- ["background", "itself", "setup", "supervised", "task"],
        do: "#{kind} #{n}"
      )

    assert {Enum.sort(listed), status} == {Enum.sort(["through the shop" | expected]), 0}

    plain.("bank", "events", """
    test "opens", do: Bank.on("open", 1)
    test "closes", do: Bank.on({:closed, 1}, 1)
    """)

    {out, status} = mix(project, ["pluck.callers", "Bank.on({:closed, _}, _)"])

    assert status == 0
    assert out =~ "Tests that call Bank.on({:closed, _}, _): 1\n"
    assert out =~ ~r/_test\.exs:\d+ test closes$/m
  end

  # Three test files, each of whose tests says that it ran.
  defp three_files(project) do
    noted(project, "shop", "paying", "pays", "Shop.paid([1])")
    noted(project, "shop", "owing", "owes", "Shop.owed([1])")
    noted(project, "bank", "closing", "closes", "Bank.close(1)")
  end

  defp noted(project, app, file, name, call) do
    note = "File.write!(#{inspect(Path.join(project, "ran"))}, \"#{name} \", [:append])"
    plain(project, app, file, ~s|test "#{name}" do\n#{call}\n#{note}\nend|)
  end

  # What is listed, which tests ran for it, and all that was said.
  defp callers(project, function, from \\ "") do
    ran = Path.join(project, "ran")
    File.rm(ran)
    {out, status} = mix(Path.join(project, from), ["pluck.callers", function])
    assert status == 0, out
    listed = for [_, name] <- Regex.scan(~r/_test\.exs:\d+ test (.+)$/m, out), do: name
    ran = if File.exists?(ran), do: ran |> File.read!() |> String.split() |> Enum.sort(), else: []
    {Enum.sort(listed), ran, out}
  end

  test "OSS-9 S1, S5: with no map all the tests run and it is saved, and then none run",
       %{project: project} do
    three_files(project)
    assert {["pays"], ["closes", "owes", "pays"], out} = callers(project, "Bank.take/2")
    assert out =~ "1 test calls Bank.take/2. The map is current."
    assert map_size(saved_map(project)) == 3

    assert {["owes", "pays"], [], out} = callers(project, "Shop.total/1")
    assert out =~ "2 tests call Shop.total/1. The map is current."
    assert {[], [], _} = callers(project, "Bank.fee/2")

    # From inside one app, a caller in another is not checked, and is not kept quiet either.
    assert {[], [], out} = callers(project, "Bank.take/2", "apps/bank")
    refute out =~ "The map is current"
    assert out =~ "By the saved map, 1 test file outside this app called it too"
    assert out =~ "shop/test/paying_test.exs"

    # Where mix was not told that this is a command for tests, it starts again as one.
    for file <- ["mix.exs", "apps/bank/mix.exs", "apps/shop/mix.exs"] do
      file = Path.join(project, file)
      text = file |> File.read!() |> String.replace("only: :test", "only: [:dev, :test]")
      File.write!(file, String.replace(text, ~s|"pluck.callers": :test, |, ""))
    end

    assert {["owes", "pays"], [], out} = callers(project, "Shop.total/1")
    assert out =~ "2 tests call Shop.total/1. The map is current."
  end

  test "OSS-9 S2, S4: a changed test file runs again if it called the function, and is named if not",
       %{project: project} do
    three_files(project)
    {out, status} = mix(project, ["pluck.itall"])
    assert status == 0, out

    noted(project, "shop", "paying", "pays", "Shop.total([1])")
    assert {[], ["pays"], out} = callers(project, "Bank.take/2")
    assert out =~ "The map is current."

    noted(project, "bank", "closing", "closes", "Bank.take(1, 1)")
    assert {[], [], out} = callers(project, "Bank.take/2")
    refute out =~ "The map is current."

    assert out =~
             "1 other test file changed since the map was saved and may call it too: " <>
               "apps/bank/test/closing_test.exs."

    # An app may keep tests in another folder too, and an umbrella its apps in a folder of any name.
    mix_file = Path.join(project, "apps/bank/mix.exs")
    more = ~s|test_paths: ["test", "checks"], version:|
    File.write!(mix_file, String.replace(File.read!(mix_file), "version:", more))
    write(project, "apps/bank/checks/test_helper.exs", "")
    write(project, "apps/bank/checks/new_test.exs", "")
    write(project, "apps/shop/test/test_helper.exs", "ExUnit.start(exclude: :slow)")
    slow = ~s|@tag :slow\ntest "slowly", do: Shop.owed([1])\n|
    plain(project, "shop", "owing", slow <> ~s|test "owes", do: Shop.owed([1])|)
    top = Path.join(project, "mix.exs")

    File.write!(
      top,
      String.replace(File.read!(top), ~s|apps_path: "apps"|, ~s|apps_path: "packages"|)
    )

    File.rename!(Path.join(project, "apps"), Path.join(project, "packages"))
    {out, status} = mix(project, ["pluck.itall", "--include", "slow"])
    assert status == 0, out
    new = "packages/bank/checks/new_test.exs"
    write(project, new, "# Changed.")
    assert {["owes", "slowly"], [], out} = callers(project, "Shop.owed/1")
    assert out =~ "1 other test file changed since the map was saved and may call it too: #{new}."

    # What a run leaves out stays in the map, and the answer says that it may be old.
    owing = Path.join(project, "packages/shop/test/owing_test.exs")
    File.write!(owing, String.replace(File.read!(owing), "owes", "owes now"))
    assert {["owes now", "slowly"], [], out} = callers(project, "Shop.owed/1")
    assert out =~ "Not every test ran in these"
  end

  test "OSS-9 S3: a test file runs again when code it ran or a test helper changed",
       %{project: project} do
    three_files(project)
    {out, status} = mix(project, ["pluck.itall"])
    assert status == 0, out

    bank = Path.join(project, "apps/bank/lib/bank.ex")

    changed =
      String.replace(
        File.read!(bank),
        "def close(account), do: account",
        "def close(account), do: add(account, 1)"
      )

    File.write!(bank, changed)
    assert {["closes"], ["closes"], out} = callers(project, "Bank.close/1")
    assert out =~ "2 other test files ran code that changed since the map was saved"
    assert {["closes", "owes", "pays"], ["owes", "pays"], _} = callers(project, "Bank.add/2")

    write(project, "apps/bank/test/test_helper.exs", "ExUnit.start(seed: 0)")
    assert {["closes"], ["closes"], out} = callers(project, "Bank.close/1")
    assert out =~ "The map is current."

    # Loading a module again ends the VM's counts for it, so any test may have run it.
    write(project, "apps/shop/test/loading_test.exs", """
    defmodule Shop.LoadingTest do
      use ExUnit.Case

      test "loads again" do
        :code.purge(Bank)
        {:module, _} = :code.load_file(Bank)
      end
    end
    """)

    {out, status} = mix(project, ["pluck.itall"])
    assert status == 0, out
    File.write!(bank, String.replace(File.read!(bank), "a - b", "a - b + 1"))
    assert {["pays"], ["pays"], _} = callers(project, "Shop.paid/2")
  end
end
