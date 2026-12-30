defmodule Mix.Tasks.Pluck.ItallTest do
  use Pluck.MadeProject, async: true

  test "every function is listed with the tests that call it, in any app, or as called by none",
       %{project: project} do
    test_file(project, "bank", "money", """
    checks &Bank.add/2
    test "adds", do: Bank.add(1, 1)

    test "adds in a task", do: Task.await(Task.async(fn -> Bank.add(2, 2) end))
    test "calls nothing", do: :ok
    """)

    test_file(project, "shop", "money", """
    checks &Shop.less/2
    test "takes something off", do: Shop.paid([3], off: 1)

    test "pays in full", do: Shop.paid([3])
    """)

    {out, status} = mix(project, ["pluck.itall"])
    assert status == 0, out

    [_, file] = Regex.run(~r/on each line: (.+)$/m, out)
    whole = project |> Path.join(file) |> File.read!()

    calls =
      for [_, fun, test] <- Regex.scan(~r/^  (\S+)  \S+:\d+ test (.+)$/m, whole), do: {fun, test}

    paid =
      for fun <- ["Bank.add/2", "Bank.take/2", "Shop.paid/2", "Shop.total/1"],
          test <- ["pays in full", "takes something off"],
          do: {fun, test}

    assert Enum.sort(calls) ==
             Enum.sort(
               paid ++
                 [
                   {"Bank.add/2", "adds (labeled)"},
                   {"Bank.add/2", "adds in a task"},
                   {"Shop.less/2", "pays in full"},
                   {"Shop.less/2", "takes something off (labeled)"}
                 ]
             )

    # `Bank.Application.start/2` ran before any test did.
    for uncalled <- [
          "Bank.close/1",
          "Bank.fee/2",
          "Bank.in_background/1",
          "Bank.Application.start/2"
        ],
        do: assert(out =~ ~r/apps\/bank\/lib\/bank\.ex:\d+ #{Regex.escape(uncalled)}$/m)

    assert out =~ "Functions that no test in this run calls: 6"
    assert out =~ ~r/same functions: 4, in 2 groups/

    # One app's tests: its own functions only, named by the ones that fewest tests call.
    test_file(project, "shop", "total", ~s|test "adds up", do: Shop.total([3])|, "")
    {out, status} = mix(project, ["pluck.itall", "apps/shop/test"])

    assert status == 0, out
    assert out =~ "Pluck mapped 4 functions and 3 tests."
    assert out =~ "2 tests run Shop.less/2, Shop.paid/2, Shop.total/1\n"
    refute out =~ "Bank."

    {out, status} = mix(project, ["pluck.itall", "--only", "nothing"])
    assert status != 0
    assert out =~ "no test ran, so there is nothing to map"
  end
end
