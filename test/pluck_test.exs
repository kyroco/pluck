defmodule PluckTest do
  use Pluck.MadeProject, async: true

  test "a label for a function the test never calls fails the test and names the function",
       %{project: project} do
    test_file(project, "bank", "wrong", """
    checks &Bank.take/2
    test "wrong", do: Bank.add(1, 1)

    checks &Bank.add/2
    checks &Bank.take/2
    test "half wrong", do: Bank.add(1, 1)

    checks &Bank.fee/1
    test "wrong arity", do: Bank.fee(100, share: 10)
    """)

    {out, status} = mix(project, ["test"])

    assert status != 0
    assert failed(out) == ["half wrong", "wrong", "wrong arity"]
    assert out =~ "Bank.take/2"
    assert out =~ "Bank.fee/1, and never called it. It called Bank.fee/2."
  end

  test "a label for a function that does not exist fails the test and names the function",
       %{project: project} do
    test_file(project, "bank", "renamed", """
    checks &Bank.gone/2
    test "renamed", do: Bank.add(1, 1)
    """)

    {out, status} = mix(project, ["test"])

    assert status != 0
    assert failed(out) == ["renamed"]
    assert out =~ "Bank.gone/2"
  end

  test "a call by the test or by a process working for it passes, and credits no other test",
       %{project: project} do
    for n <- 1..8 do
      test_file(project, "bank", "right#{n}", """
      checks &Bank.add/2
      test "itself", do: for(n <- 1..200, do: Bank.add(n, n))

      checks &Bank.add/2
      test "a task that ends at once", do: Task.await(Task.async(fn -> Bank.add(1, 1) end))

      checks &Bank.add/2
      test "a supervised process", do: start_supervised!({Agent, fn -> Bank.add(1, 1) end})

      checks &Bank.add/2
      test "a bare process that ends at once" do
        me = self()
        spawn(fn -> send(me, Bank.add(1, 1)) end)
        assert_receive 2
      end

      checks &Bank.add/2
      test "a process the app started", do: Bank.in_background(fn -> Bank.add(1, 1) end)
      """)

      # Holds its turn until a test beside it has called the function.
      test_file(project, "bank", "idle#{n}", """
      checks &Bank.add/2
      test "idle #{n}" do
        session = :trace.session_create(:beside, self(), [])
        :trace.function(session, {Bank, :add, 2}, true, [])
        :trace.process(session, :all, true, [:call, :arity])
        receive do {:trace, _, :call, _} -> :ok after 2_000 -> :ok end
        :trace.session_destroy(session)
      end
      """)
    end

    {out, _status} = mix(project, ["test", "--max-cases", "16"])

    assert failed(out) == Enum.sort(for n <- 1..8, do: "idle #{n}")
  end
end
