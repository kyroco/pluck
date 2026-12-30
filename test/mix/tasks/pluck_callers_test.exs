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
  defp callers(project, function) do
    ran = Path.join(project, "ran")
    File.rm(ran)
    {out, status} = mix(project, ["pluck.callers", function])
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
  end
end
