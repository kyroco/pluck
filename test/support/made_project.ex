defmodule Pluck.MadeProject do
  @moduledoc false
  # Each test writes tests into a throwaway umbrella of two apps, `bank` and `shop`, and runs mix
  # there from the top, as a project that uses Pluck does.
  use ExUnit.CaseTemplate

  using do
    quote do
      import Pluck.MadeProject
      @moduletag timeout: 180_000
    end
  end

  setup_all do
    base =
      Path.join(
        System.tmp_dir!(),
        "pluck_test_#{System.unique_integer([:positive])}_#{System.pid()}"
      )

    on_exit(fn -> File.rm_rf!(base) end)
    made = Path.join(base, "made")

    write(made, "mix.exs", """
    defmodule Made.MixProject do
      use Mix.Project
      def project, do: [apps_path: "apps", version: "0.1.0", deps: [], aliases: [ready: ["test", "pluck.check"]]]
      def cli, do: [preferred_envs: ["pluck.check": :test, "pluck.callers": :test, "pluck.itall": :test, "pluck.tests": :test, ready: :test]]
    end
    """)

    write(made, ".gitignore", "/_build/")

    write(made, "config/config.exs", """
    import Config
    config :pluck, one_file_per_function: [topic: :money]
    """)

    app(made, "bank", pluck(), "mod: {Bank.Application, []}")
    app(made, "shop", "{:bank, in_umbrella: true}, #{pluck()}")

    write(made, "apps/bank/lib/bank.ex", """
    defmodule Bank do
      def add(a, b), do: a + b
      def take(a, b), do: a - b
      def close(account), do: account

      def on("open", _params), do: :opened
      def on({:closed, _id}, _params), do: :closed
      def on(_event, _params), do: :ignored
      def fee(amount, opts \\\\ []), do: div(amount, opts[:share] || 100)

      # Hands the work to a process of the app's own, which the caller did not start and which
      # says who it works for, as a page does. It ends with the work, so nobody can ask it later.
      def in_background(work) do
        me = self()

        Task.Supervisor.start_child(Bank.Tasks, fn ->
          work.()
          send(me, :worked)
        end)

        receive do
          :worked -> :ok
        end
      end
    end

    defmodule Bank.Application do
      use Application

      def start(_type, _args),
        do: Supervisor.start_link([{Task.Supervisor, name: Bank.Tasks}], strategy: :one_for_one)
    end
    """)

    write(made, "apps/shop/lib/shop.ex", """
    defmodule Shop do
      def total(prices), do: Enum.reduce(prices, 0, &Bank.add/2)
      def paid(prices, opts \\\\ []), do: prices |> total() |> less(opts[:off] || 0)
      defp less(sum, off), do: Bank.take(sum, off)
      def owed(prices), do: total(prices)
    end
    """)

    {out, status} = mix(made, ["compile"])
    assert status == 0, out
    {:ok, base: base, made: made}
  end

  setup %{base: base, made: made} do
    project = Path.join(base, "project_#{System.unique_integer([:positive])}")
    File.cp_r!(made, project, preserve_mtime: true)
    {:ok, project: project}
  end

  def pluck, do: "{:pluck, path: #{inspect(File.cwd!())}, only: :test}"

  def app(project, app, deps, application \\ "") do
    write(project, "apps/#{app}/mix.exs", """
    defmodule Made.#{Macro.camelize(app)}.MixProject do
      use Mix.Project
      def project do
        [app: :#{app}, version: "0.1.0", deps: [#{deps}],
         build_path: "../../_build", config_path: "../../config/config.exs",
         deps_path: "../../deps", lockfile: "../../mix.lock"]
      end
      def application, do: [#{application}]
      def cli, do: [preferred_envs: ["pluck.callers": :test]]
    end
    """)

    write(project, "apps/#{app}/test/test_helper.exs", "ExUnit.start()")
  end

  def labeled(name) do
    """
    @tag topic: :money
    checks &Bank.add/2
    test "#{name}", do: Bank.add(1, 1)
    """
  end

  def test_file(project, app, name, tests, use_pluck \\ "use Pluck") do
    write(project, "apps/#{app}/test/#{name}_test.exs", """
    defmodule #{Macro.camelize(app)}.#{Macro.camelize(name)}Test do
      use ExUnit.Case, async: true
      #{use_pluck}
      #{tests}
    end
    """)
  end

  def plain(project, app, name, tests), do: test_file(project, app, name, tests, "")

  # The line of each test file in the map that Pluck saved.
  def saved_map(project) do
    for line <- File.stream!(Path.join(project, "_build/test/pluck_map.jsonl")),
        into: %{},
        do: line |> JSON.decode!() |> Map.pop!("file")
  end

  def write(project, path, text) do
    path = Path.join(project, path)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, text)
  end

  # Runs as a shell of its own would, with nothing left over from the mix that runs this test.
  def mix(project, args), do: cmd(project, "mix", args)

  def git(project, args) do
    who = ~w(-c user.name=Made -c user.email=made@example.com -c core.hooksPath=/dev/null)
    assert {_, 0} = cmd(project, "git", who ++ ["-c", "commit.gpgsign=false" | args])
  end

  # A git hook sets GIT_DIR, which would point git at the repository being pushed.
  defp cmd(project, program, args) do
    cleared =
      for {name, _} <- System.get_env(),
          String.starts_with?(name, ["MIX_", "GIT_", "PLUCK_"]),
          do: {name, nil}

    System.cmd(program, args,
      cd: project,
      env: [{"NO_COLOR", "1"} | cleared],
      stderr_to_stdout: true
    )
  end

  def failed(out), do: names(~r/^\s+\d+\) test (.+) \(/m, out)
  def ran(out), do: names(~r/\r\s+\* test (.+) \([\d.]+ms\)/, out)

  defp names(pattern, out),
    do: pattern |> Regex.scan(out) |> Enum.map(&List.last/1) |> Enum.uniq() |> Enum.sort()
end
