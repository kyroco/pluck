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
end
