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

  test "OSS-30 S1: running one test file changes only that file's part of the map",
       %{project: project} do
    plain(project, "bank", "adding", ~s|test "adds", do: Bank.add(1, 1)|)
    plain(project, "shop", "owing", ~s|test "owes", do: Shop.owed([1])|)

    plain(project, "shop", "paying", """
    test "pays", do: Shop.paid([1])
    test "totals", do: Shop.total([1])
    """)

    {out, status} = mix(project, ["pluck.itall"])
    assert status == 0, out
    before = saved_map(project)

    paying = "apps/shop/test/paying_test.exs"
    assert Enum.sort(before[paying]["tests"]["totals"]) == ["Bank.add/2", "Shop.total/1"]

    plain(project, "shop", "paying", """
    test "pays", do: Shop.owed([1])
    test "totals", do: Shop.total([1])
    """)

    {out, status} = mix(project, ["pluck.itall", paying])
    assert status == 0, out
    later = saved_map(project)
    assert Map.delete(later, paying) == Map.delete(before, paying)
    assert "Shop.owed/1" in later[paying]["tests"]["pays"]
    assert "Shop.paid/2" not in later[paying]["tests"]["pays"]

    # One test of the file: the others keep what they called.
    {out, status} = mix(project, ["pluck.itall", "#{paying}:4"])
    assert status == 0, out
    assert saved_map(project) == later

    # Mix also takes a path as it is inside the app.
    {out, status} = mix(project, ["pluck.itall", "test/paying_test.exs"])
    assert status == 0, out
    assert saved_map(project) == later

    # A run that picks the files itself leaves the others as they were, though they changed.
    plain(project, "shop", "owing", ~s|test "owes", do: Shop.paid([1])|)
    plain(project, "bank", "adding", ~s|test "adds", do: assert(Bank.add(1, 1) == 3)|)
    {out, status} = mix(project, ["pluck.itall", "apps/bank/test/adding_test.exs"])
    assert status != 0
    assert out =~ "1) test adds"
    {_, _} = mix(project, ["pluck.itall", "--failed"])
    owing = "apps/shop/test/owing_test.exs"
    assert saved_map(project)[owing] == before[owing]

    write(project, "apps/shop/test/test_helper.exs", "ExUnit.start(exclude: :slow)")

    # Two modules of one file can have a test of the same name.
    write(project, owing, """
    defmodule A do
      use ExUnit.Case
      test "owes", do: Shop.owed([1])
      @tag :slow
      test "waits", do: Shop.total([1])
    end

    defmodule B do
      use ExUnit.Case
      test "owes", do: Shop.paid([1])
    end
    """)

    {_, 0} = mix(project, ["pluck.itall", owing])
    twins = saved_map(project)[owing]
    assert map_size(twins["tests"]) == 2
    {_, 0} = mix(project, ["pluck.itall", "#{owing}:3"])
    assert saved_map(project)[owing] == twins

    # What a run adds to a file that did not change is added, and an option's value is no path.
    {_, 0} = mix(project, ["pluck.itall", owing, "--only", "slow"])
    more = saved_map(project)[owing]

    assert {%{"waits" => ["Bank.add/2", "Shop.total/1"]}, rest} =
             Map.split(more["tests"], ["waits"])

    assert {rest, more["fingerprint"]} == {twins["tests"], twins["fingerprint"]}
    {_, 0} = mix(project, ["pluck.itall", owing, "--include", "test"])
    assert saved_map(project)[paying] == later[paying]

    # A run that stops before the second module leaves what that one calls.
    file = Path.join(project, owing)

    File.write!(
      file,
      String.replace(File.read!(file), "Shop.owed([1])", "assert(Shop.owed([1]) == 3)")
    )

    {_, _} = mix(project, ["pluck.itall", owing, "--include", "slow"])
    twins = saved_map(project)[owing]
    assert map_size(twins["tests"]) == 3
    {out, _} = mix(project, ["pluck.itall", owing, "--max-failures=1", "--seed=0"])
    assert out =~ "Pluck mapped 4 functions and 1 test."
    assert saved_map(project)[owing] == twins

    # A test that is gone leaves the map, also when no code changed.
    write(project, "apps/shop/test/made/one", "")
    write(project, "apps/shop/test/made/two", "")

    plain(project, "shop", "owing", """
    for path <- Path.wildcard(Path.join(__DIR__, "made/*")) do
      test Path.basename(path), do: Shop.owed([1])
    end
    """)

    {_, 0} = mix(project, ["pluck.itall", owing])
    assert Map.keys(saved_map(project)[owing]["tests"]) == ["one", "two"]
    File.rm!(Path.join(project, "apps/shop/test/made/two"))
    {_, 0} = mix(project, ["pluck.itall", owing])
    assert Map.keys(saved_map(project)[owing]["tests"]) == ["one"]
  end

  test "OSS-30 S2: a call into an app whose own tests did not run is in the map",
       %{project: project} do
    plain(project, "bank", "adding", ~s|test "adds", do: Bank.add(1, 1)|)
    plain(project, "shop", "paying", ~s|test "pays", do: Shop.paid([1])|)

    {out, status} = mix(project, ["pluck.itall", "apps/shop/test"])
    assert status == 0, out

    assert %{"apps/shop/test/paying_test.exs" => %{"tests" => %{"pays" => calls}}} =
             saved_map(project)

    assert Enum.sort(calls) ==
             ["Bank.add/2", "Bank.take/2", "Shop.less/2", "Shop.paid/2", "Shop.total/1"]
  end

  test "OSS-30 S3: a call made in setup_all is tied to its test file", %{project: project} do
    plain(project, "bank", "closing", ~s|test "closes", do: Bank.close(1)|)

    plain(project, "shop", "opening", """
    setup_all do
      Shop.owed([1])
      Task.await(Task.async(fn -> Bank.take(1, 1) end))
      on_exit(fn -> Bank.fee(1) end)
    end

    test "opens", do: Shop.total([1])
    """)

    {out, status} = mix(project, ["pluck.itall"])
    assert status == 0, out
    map = saved_map(project)
    opening = map["apps/shop/test/opening_test.exs"]

    assert Enum.sort(opening["setup_all"]) ==
             ["Bank.add/2", "Bank.fee/2", "Bank.take/2", "Shop.owed/1", "Shop.total/1"]

    assert Enum.sort(opening["tests"]["opens"]) == ["Bank.add/2", "Shop.total/1"]
    assert map["apps/bank/test/closing_test.exs"]["setup_all"] == []
  end
end
