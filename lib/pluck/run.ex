defmodule Pluck.Run do
  @moduledoc false
  # Runs `mix test` with one of Pluck's own formatters and hands back what that collected, from
  # every app when the run starts at the top of an umbrella. It is a mix of its own, because one mix
  # loads the test files only once: a `test` beside this one in the same command would run nothing.

  @out "PLUCK_OUT"
  @given "PLUCK_GIVEN"

  def collect(formatter, args, given \\ "") do
    out =
      Path.join(System.tmp_dir!(), "pluck_#{System.pid()}_#{System.unique_integer([:positive])}")

    File.write!(out, "")

    try do
      env = [{@out, out}, {@given, given}, {"MIX_ENV", System.get_env("MIX_ENV", "test")}]
      args = ["pluck.run" | args] ++ ["--formatter", inspect(formatter)]
      {_, status} = System.cmd("mix", args, env: env, into: IO.stream(), stderr_to_stdout: true)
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

  def given, do: System.fetch_env!(@given)

  def add(found) do
    line = found |> :erlang.term_to_binary() |> Base.encode64()
    File.write!(System.fetch_env!(@out), line <> "\n", [:append])
  end

  def describe(test) do
    %{file: test.tags.file, line: test.tags.line, module: test.module, name: test.name}
    |> Map.put(:labels, Pluck.labels(test.tags))
  end

  def where(test), do: "#{Path.relative_to_cwd(test.file)}:#{test.line} #{test.name}"

  defp decode(line), do: line |> String.trim() |> Base.decode64!() |> :erlang.binary_to_term()
end
