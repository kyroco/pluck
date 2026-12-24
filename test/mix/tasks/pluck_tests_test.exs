defmodule Mix.Tasks.Pluck.TestsTest do
  use Pluck.MadeProject, async: true

  test "the tests labeled for a function or a module are listed, and none of them runs",
       %{project: project} do
    test_file(project, "bank", "money", """
    checks &Bank.fee/1
    test "the usual share", do: raise("ran")

    checks &Bank.fee/2
    @tag :skip
    test "a share of one's own", do: raise("ran")

    checks Bank.on("open", _)
    test "opens", do: raise("ran")

    checks Bank.on({:closed, _}, _)
    test "closes", do: raise("ran")

    checks &Bank.add/2
    test "adds", do: raise("ran")
    test "not labeled", do: raise("ran")
    """)

    listed = fn name ->
      {out, status} = mix(project, ["pluck.tests", name])
      {for([_, test] <- Regex.scan(~r/_test\.exs:\d+ test (.+)$/m, out), do: test), status, out}
    end

    assert {["the usual share", "a share of one's own"], 0, _} = listed.("Bank.fee/2")
    assert {["the usual share", "a share of one's own"], 0, _} = listed.("Bank.fee/1")

    assert {["the usual share", "a share of one's own", "opens", "closes", "adds"], 0, _} =
             listed.("Bank")

    assert {["opens", "closes"], 0, _} = listed.("Bank.on/2")
    assert {["closes"], 0, out} = listed.("Bank.on( {:closed,_},_ )")
    assert out =~ "checking Bank.on({:closed, _}, _): 1"

    assert {[], 0, out} = listed.("Bank.close/1")
    assert out =~ ~s(mix pluck.callers "Bank.close/1")

    assert {[], 1, out} = listed.("Bank.clse/1")
    assert out =~ "no app here has a function Bank.clse/1"
  end

  test "with no function named, it says where the tests are and which have no label",
       %{project: project} do
    test_file(project, "bank", "many", """
    for n <- 1..3 do
      checks &Bank.add/2
      test "adds \#{n}", do: raise("ran")
    end

    checks &Bank.fee/1
    test "fee", do: raise("ran")

    unlabeled "reads a settings file"
    test "settings", do: raise("ran")

    test "nobody looked", do: raise("ran")
    """)

    test_file(project, "shop", "more", """
    checks &Bank.add/2
    test "adds too", do: raise("ran")

    checks &Shop.owed/1
    test "owed", do: raise("ran")
    """)

    {out, status} = mix(project, ["pluck.tests"])

    assert status == 0, out
    assert out =~ "Tests: 8. They name 3 functions. 1 says why it names none, and 1 has neither."
    assert out =~ "\n  Bank.add/2: 4 tests in 2 files\n  Bank.fee/2: 1 test in 1 file\n"
    assert out =~ ~r/more_test\.exs:\d+ test owed: Shop\.owed\/1 only calls Shop\.total\/1\n/

    whole = File.read!(Path.join(project, "_build/test/pluck_tests.txt"))
    assert whole =~ ~r/many_test\.exs:\d+ test settings: reads a settings file\n/
    assert whole =~ ~r/many_test\.exs:\d+ test nobody looked\n/

    {out, 0} = mix(project, ["pluck.tests", "apps/shop/test"])
    assert out =~ "Tests: 2. They name 2 functions."
  end
end
