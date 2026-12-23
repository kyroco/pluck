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
end
