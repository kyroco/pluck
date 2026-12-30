defmodule Pluck.Run do
  @moduledoc false
  # Runs `mix test` with one of Pluck's own formatters and hands back what that collected, from
  # every app when the run starts at the top of an umbrella. It is a mix of its own, because one mix
  # loads the test files only once: a `test` beside this one in the same command would run nothing.

  @out "PLUCK_OUT"
  @given "PLUCK_GIVEN"

  # The map belongs to the environment that the tests run in, which mix may not have been told.
  def in_test_env(args, task, fun) do
    if "#{Mix.env()}" == System.get_env("MIX_ENV", "test") do
      fun.()
    else
      options = [env: [{"MIX_ENV", "test"}], into: IO.stream(), stderr_to_stdout: true]
      {_, status} = System.cmd("mix", [task | args], options)
      if status != 0, do: exit({:shutdown, status})
    end
  end

  # `quiet: true` shows what mix prints only when the run fails. `cd` is where to run it.
  def collect(formatter, args, given, opts \\ []) do
    out =
      Path.join(System.tmp_dir!(), "pluck_#{System.pid()}_#{System.unique_integer([:positive])}")

    File.write!(out, "")

    try do
      env = [
        {@out, out},
        {@given, encode(given)},
        {"MIX_ENV", System.get_env("MIX_ENV", "test")}
      ]

      args = ["pluck.run" | args] ++ ["--formatter", inspect(formatter)]
      into = if opts[:quiet], do: "", else: IO.stream()
      options = [env: env, into: into, stderr_to_stdout: true, cd: opts[:cd] || File.cwd!()]
      {printed, status} = System.cmd("mix", args, options)
      if opts[:quiet] && status != 0, do: IO.write(printed)
      found = out |> File.stream!() |> Enum.flat_map(&decode/1)

      if status == 0 and :started not in found do
        Mix.raise(
          "mix test ran without Pluck's formatter. If mix.exs has an alias for test, end it in \"test\""
        )
      end

      {status, Enum.reject(found, &(&1 == :started))}
    after
      File.rm(out)
    end
  end

  # True in the mix that `collect` started. An alias that makes `test` run one of Pluck's commands
  # brings that mix back here, and would go round for ever.
  def inside?, do: System.get_env(@out) != nil

  def given, do: @given |> System.fetch_env!() |> decode()

  def add(found), do: File.write!(System.fetch_env!(@out), encode(found) <> "\n", [:append])

  # `functions` are the labels as their author wrote the functions, with every default argument.
  def describe(test) do
    labels = Pluck.labels(test.tags)

    %{
      file: test.tags.file,
      line: test.tags.line,
      module: test.module,
      name: test.name,
      labels: labels,
      reason: Pluck.reason(test.tags),
      functions: labels |> Enum.map(&Pluck.Functions.full/1) |> Enum.uniq()
    }
  end

  def lost(found), do: for({:lost, modules} <- found, module <- modules, uniq: true, do: module)

  # Loading a module again ends the VM's counts for it.
  def report_lost(found) do
    modules = found |> lost() |> Enum.map(&inspect/1) |> Enum.sort()

    if modules != [] do
      Mix.shell().info(
        "\nA test loaded these modules again, and what called them before that is lost, so they may " <>
          "have more tests than you see here: #{Enum.join(modules, ", ")}"
      )
    end
  end

  def where(test), do: "#{Path.relative_to_cwd(test.file)}:#{test.line} #{test.name}"

  defp encode(term), do: term |> :erlang.term_to_binary([:compressed]) |> Base.encode64()
  defp decode(line), do: line |> String.trim() |> Base.decode64!() |> :erlang.binary_to_term()
end
