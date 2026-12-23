defmodule Pluck.ApplicationTest do
  use Pluck.MadeProject, async: true

  test "mix test --only runs the tests labeled for a function or a module, in every app",
       %{project: project} do
    test_file(project, "bank", "money", """
    checks &Bank.add/2
    test "adds", do: Bank.add(1, 1)

    checks &Bank.take/2
    test "takes", do: Bank.take(1, 1)

    test "calls it with no label", do: Bank.add(1, 1)

    @tag :AWS
    test "has a capital letter tag of its own", do: :ok
    """)

    test_file(project, "shop", "money", """
    checks &Bank.add/2
    test "totals", do: Shop.total([1, 2])

    checks &Shop.total/1
    test "shops", do: Shop.total([1, 2])
    """)

    {out, status} = mix(project, ["test", "--trace", "--only", "Bank.add/2"])
    assert {ran(out), status} == {["adds", "totals"], 0}

    {out, status} = mix(project, ["test", "--trace", "--only", "Bank"])
    assert {ran(out), status} == {["adds", "takes", "totals"], 0}

    {out, status} = mix(project, ["test", "--trace", "--only", "AWS"])
    assert {ran(out), status} == {["has a capital letter tag of its own"], 0}
  end

  test "asking for a function no test is labeled for fails, and says how to find its callers",
       %{project: project} do
    # The first tests of a project that has just added Pluck, whose last app does without it.
    app(project, "shop", "{:bank, in_umbrella: true}")
    test_file(project, "bank", "money", ~s|test "closes", do: Bank.close(1)|, "")
    test_file(project, "shop", "money", ~s|test "totals", do: Shop.total([1])|, "")

    {out, status} = mix(project, ["test", "--only", "Bank.close/1"])

    assert status != 0
    assert out =~ ~s(mix pluck.callers "Bank.close/1")
  end
end
