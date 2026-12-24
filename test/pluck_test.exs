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

  test "a label with values passes only when the function was called with them", %{
    project: project
  } do
    test_file(project, "bank", "events", """
    checks Bank.on("open", _)
    test "a value", do: Bank.on("open", %{})

    checks Bank.on({:closed, _}, _)
    test "a tuple in a task", do: Task.await(Task.async(fn -> Bank.on({:closed, 1}, 2) end))

    checks Bank.on("open", _)
    checks Bank.on({:closed, _}, _)
    checks &Bank.on/2
    test "several at once" do
      for event <- ["open", :other, {:closed}, {:closed, 1}], do: Bank.on(event, 1)
    end

    checks Bank.on(_, _)
    test "any values", do: Bank.on(:other, 1)

    checks Bank.on("opne", _)
    test "a typo", do: Bank.on("open", 1)

    checks Bank.on({:closed, _}, _)
    checks Bank.on("open", _)
    test "one of two", do: Bank.on({:closed, 1}, 1)

    checks Bank.on({:closed, _}, _)
    test "tuples of other sizes", do: for(event <- [{:closed}, {:closed, 1, 2}], do: Bank.on(event, 1))

    checks Bank.on("open", _)
    test "never called", do: :ok
    """)

    {out, status} = mix(project, ["test", "--warnings-as-errors"])

    assert status != 0
    assert failed(out) == ["a typo", "never called", "one of two", "tuples of other sizes"]

    assert out =~
             ~s|checking Bank.on("opne", _). It called Bank.on/2, but never with those values.|

    assert out =~ ~s|checking Bank.on("open", _), and never called it.|
  end

  # Pluck follows a function in another way once calls pile up faster than it reads them, as they
  # do here while it is held.
  defp busy do
    """
    (held =
       for pid <- Process.list(),
           {module, _, _} <- [:proc_lib.translate_initial_call(pid)],
           module == Pluck.Watch,
           do: pid

     Enum.each(held, &:sys.suspend/1)
     for(_ <- 1..20_000, do: Bank.add(1, 1))
     Enum.each(held, &:sys.resume/1)
     for(pid <- held, do: true = {Bank, :add, 2} in :sys.get_state(pid).busy))
    """
  end

  test "a function that tests call very often leaves nothing waiting, labeled or mapped",
       %{project: project} do
    for n <- 1..4 do
      test_file(project, "bank", "busy#{n}", """
      checks &Bank.add/2
      test "busy #{n}" do
        for n <- 1..1_000_000, do: Bank.add(n, n)
        waiting = for pid <- Process.list(), {_, n} <- [Process.info(pid, :message_queue_len)], do: n
        assert Enum.max(waiting) < 2_000_000
      end
      """)
    end

    {out, _status} = mix(project, ["test"])
    assert failed(out) == []

    {out, status} = mix(project, ["pluck.itall"])
    assert status == 0, out
    assert out =~ "4 tests run Bank.add/2"
  end

  test "a server that works for one test after another counts only for the one it works for",
       %{project: project} do
    for {name, work} <- [
          seldom: "Bank.add(1, 1)",
          often: busy() <> "Bank.add(1, 1)"
        ] do
      test_file(project, "bank", "server_#{name}", """
      setup_all do: {:ok, server: start_supervised!({Agent, fn -> 0 end})}

      defp by(server, work) do
        me = self()
        Agent.get(server, fn _ -> {Process.put(:"$callers", [me]), work.()} end)
      end

      checks &Bank.add/2
      test "first", %{server: server}, do: by(server, fn -> #{work} end)

      checks &Bank.add/2
      test "second", %{server: server}, do: by(server, fn -> Bank.take(1, 1) end)

      checks &Bank.add/2
      test "third", %{server: server}, do: by(server, fn -> Bank.add(1, 1) end)
      """)

      {out, _status} =
        mix(project, ["test", "--seed", "0", "apps/bank/test/server_#{name}_test.exs"])

      assert failed(out) == ["second"]
    end
  end

  test "a function that ran in a process of no test is named in the failure", %{project: project} do
    test_file(project, "bank", "server", """
    setup_all do: {:ok, server: start_supervised!({Agent, fn -> 0 end})}

    checks &Bank.add/2
    test "asked", %{server: server}, do: Agent.get(server, fn _ -> Bank.add(1, 1) end)

    checks &Bank.add/2
    test "not asked", do: :ok
    """)

    {out, _status} = mix(project, ["test", "--seed", "0"])

    assert failed(out) == ["asked", "not asked"]
    assert out =~ "Bank.add/2, and never called it. It did run meanwhile, in a process that"
    assert length(String.split(out, "It did run meanwhile")) == 2
  end

  test "work that the test's own server hands to a process of the app counts", %{
    project: project
  } do
    for {name, work} <- [
          seldom: "Bank.add(1, 1)",
          often: busy() <> "Bank.add(1, 1)"
        ],
        {from, use_pluck} <- [
          test: "use Pluck\nsetup do: {:ok, server: start_supervised!({Agent, fn -> 0 end})}",
          earlier: "setup do: {:ok, server: start_supervised!({Agent, fn -> 0 end})}\nuse Pluck"
        ] do
      test_file(
        project,
        "bank",
        "hands_on_#{name}_#{from}",
        """
        defp by(server, work), do: Agent.get(server, fn _ -> Bank.in_background(work) end)

        checks &Bank.add/2
        test "asked #{name} #{from}", %{server: server}, do: by(server, fn -> #{work} end)

        checks &Bank.add/2
        test "not asked #{name} #{from}", %{server: server},
          do: by(server, fn -> Bank.take(1, 1) end)
        """,
        use_pluck
      )
    end

    {out, _status} = mix(project, ["test", "--max-cases", "1"])

    assert failed(out) ==
             Enum.sort(
               for name <- [:seldom, :often],
                   from <- [:test, :earlier],
                   do: "not asked #{name} #{from}"
             )

    refute out =~ "It did run meanwhile"
  end

  test "work in a cleanup that the test asked for counts, labeled or mapped", %{project: project} do
    for {name, work} <- [seldom: "", often: busy()] do
      test_file(project, "bank", "cleanup_#{name}", """
      checks &Bank.add/2
      test "cleans up #{name}", do: on_exit(fn -> #{work}Bank.add(1, 1) end)

      checks &Bank.add/2
      test "leaves it #{name}", do: on_exit(fn -> Bank.take(1, 1) end)
      """)
    end

    {out, _status} = mix(project, ["test", "--max-cases", "1"])
    assert failed(out) == ["leaves it often", "leaves it seldom"]

    {out, _status} =
      mix(project, ["pluck.callers", "Bank.add/2", "apps/bank/test/cleanup_seldom_test.exs"])

    assert out =~ ~r/Tests that call Bank\.add\/2: 1\n.* test cleans up seldom \(labeled\)\n/
  end

  test "work in the setup of a shared case counts, and so does its cleanup", %{project: project} do
    cases =
      for {name, use_pluck} <- [Above: "use Pluck", Without: ""] do
        test_file(
          project,
          "bank",
          "shared_#{name}",
          """
          checks &Bank.add/2
          test "in the setup, #{name}", %{sum: sum}, do: assert(sum == 2)

          checks &Bank.close/1
          test "in the cleanup, #{name}", do: :ok

          checks &Bank.fee/2
          test "nowhere, #{name}", do: :ok
          """,
          "use Bank.Case#{name}\nuse Pluck"
        )

        """
        defmodule Bank.Case#{name} do
          use ExUnit.CaseTemplate
          #{use_pluck}

          setup do
            on_exit(fn -> Bank.close(1) end)
            {:ok, sum: Bank.add(1, 1)}
          end
        end
        """
      end

    helper = Path.join(project, "apps/bank/test/test_helper.exs")
    File.write!(helper, [cases, "ExUnit.start()"])

    {out, _status} = mix(project, ["test"])
    assert Enum.sort(failed(out)) == ["nowhere, Above", "nowhere, Without"]
  end

  test "a helper with the name of a label is told apart from it", %{project: project} do
    for name <- ["checks", "unlabeled"] do
      test_file(project, "bank", "helper", """
      test "uses a helper", do: assert #{name}(fn -> 1 end) == 1
      defp #{name}(work), do: work.()
      """)

      {out, status} = mix(project, ["test"])
      assert status != 0
      assert out =~ "#{name} goes above a test, and this one is inside a function or a test"
      assert out =~ "give it another name"
    end
  end

  test "using Pluck twice, as with a shared case that uses it too, changes nothing",
       %{project: project} do
    test_file(
      project,
      "bank",
      "twice",
      """
      checks &Bank.add/2
      test "right", do: Bank.add(1, 1)

      checks &Bank.add/2
      test "wrong", do: :ok

      checks &Bank.add/2
      test "right after that", do: Bank.add(1, 1)
      """,
      "use Pluck\nuse Pluck"
    )

    {out, _status} = mix(project, ["test", "--seed", "0"])

    assert failed(out) == ["wrong"]
  end

  test "a test says why it has no label, and then it can't have one", %{project: project} do
    test_file(project, "bank", "why", """
    unlabeled "reads a settings file"
    test "says why", do: :ok

    checks &Bank.add/2
    unlabeled "reads a settings file"
    test "says both", do: Bank.add(1, 1)
    """)

    {out, _status} = mix(project, ["test"])
    assert failed(out) == ["says both"]

    test_file(project, "bank", "empty", """
    unlabeled " "
    test "says nothing", do: :ok
    """)

    {out, status} = mix(project, ["test"])
    assert status != 0
    assert out =~ "unlabeled takes the reason why the test names no function"
  end

  test "a process that an earlier setup started counts", %{project: project} do
    test_file(
      project,
      "bank",
      "earlier",
      """
      checks &Bank.add/2
      test "one", %{agent: agent}, do: Agent.get(agent, fn _ -> Bank.add(1, 1) end)

      checks &Bank.add/2
      test "two", %{agent: agent}, do: Agent.get(agent, fn _ -> Bank.add(1, 1) end)

      checks &Bank.add/2
      test "neither", do: :ok
      """,
      """
      setup do: {:ok, agent: start_supervised!({Agent, fn -> 0 end})}
      use Pluck
      """
    )

    {out, _status} = mix(project, ["test"])

    assert failed(out) == ["neither"]
  end

  test "a function is still followed after a test loads its module again", %{project: project} do
    test_file(project, "bank", "again", """
    checks &Bank.add/2
    test "busy", do: #{busy()}

    checks Bank.on("open", _)
    test "before", do: Bank.on("open", 1)

    checks &Bank.add/2
    test "load it again" do
      Bank.add(1, 1)
      :code.purge(Bank)
      {:module, Bank} = :code.load_file(Bank)
    end

    checks &Bank.close/1
    test "only in the new code" do
      :code.purge(Bank)
      {:module, Bank} = :code.load_file(Bank)
      Bank.close(:account)
    end

    checks &Bank.on/2
    test "after", do: Bank.on("open", 1)

    checks &Bank.add/2
    test "after, and busy", do: Bank.add(1, 1)

    checks &Bank.add/2
    test "after, busy and never called", do: :ok

    checks Bank.on("open", _)
    test "after, with a value", do: Bank.on("open", 1)

    checks Bank.on({:closed, _}, _)
    test "after, with another value", do: Bank.on("open", 1)
    """)

    {out, _status} = mix(project, ["test", "--seed", "0"])

    assert failed(out) == ["after, busy and never called", "after, with another value"]

    # The map has the calls to the new code, and says that it lost those before.
    {out, _status} = mix(project, ["pluck.itall", "--seed", "0"])
    map = File.read!(Path.join(project, "_build/test/pluck_itall.txt"))

    assert out =~ ~r/A test loaded these modules again, .+: Bank$/m
    assert map =~ ~r/ Bank.on\/2 .+ test after \(labeled\)$/m
    assert map =~ ~r/ Bank.close\/1 .+ test only in the new code \(labeled\)$/m
    assert map =~ "Bank.take/2 (maybe called: a test loaded its module again)"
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
