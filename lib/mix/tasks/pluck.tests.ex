defmodule Mix.Tasks.Pluck.Tests do
  @shortdoc "Lists the tests labeled for a function or a module"
  @moduledoc """
  Lists the tests labeled for a function or a module, and runs none of them.

      mix pluck.tests "Shop.Cart.total/1"
      mix pluck.tests "Shop.Cart"
      mix pluck.tests 'ShopWeb.CartLive.handle_event("add", _, _)'

  It loads only the test files whose text has a label with the function's name, so it is quick in a
  large umbrella. When no file has one, it loads them all before it says there is none.
  """
  use Mix.Task

  @impl true
  def run([given]) do
    {asked, text} =
      case Pluck.parse(given) do
        {:ok, {_, function, _} = mfa} ->
          {mfa, ~r"\.#{Regex.escape(Atom.to_string(function))}[/(]"}

        :error ->
          if given =~ ~r/^[A-Z][\w.]*$/u, do: {Module.concat([given]), ~r//}, else: usage()
      end

    # As `mix test --only` needs it, however it was typed.
    name = Pluck.name(asked)
    found = with [_ | _] = files <- files(text), do: list(asked, files)
    tests = for %{} = test <- found, do: test
    if tests == [], do: report(name, asked, list(asked, [])), else: report(name, asked, tests)
  end

  def run(_args), do: usage()

  defp files(text) do
    for app <- Map.values(Mix.Project.apps_paths() || %{app: "."}),
        file <- Path.wildcard(Path.join(app, "test/**/*_test.exs")),
        source = File.read!(file),
        source =~ "checks" and source =~ text,
        do: Path.relative_to(file, "./")
  end

  defp list(asked, files) do
    case Pluck.Run.collect(Pluck.Listing, ["--dry-run" | files], {:label, asked}, quiet: true) do
      {0, found} -> found
      {_status, _found} -> Mix.raise("the tests could not be listed, see above")
    end
  end

  defp report(name, asked, found) do
    tests = for %{} = test <- found, do: test
    tests = Enum.sort_by(tests, &{&1.file, &1.line, &1.name})
    lines = Enum.map(tests, &"  #{Pluck.Run.where(&1)}")

    cond do
      lines != [] ->
        Mix.shell().info(
          Enum.join(
            ["Tests labeled as checking #{name}: #{length(lines)}" | lines],
            "\n"
          )
        )

      :function_exists not in found ->
        Mix.raise(
          "no app here has #{if is_atom(asked), do: "a module", else: "a function"} #{name}"
        )

      true ->
        function = if is_atom(asked), do: "#{name}.function/arity", else: name

        Mix.shell().info("""
        No test is labeled as checking #{name}. That means nobody has looked yet, not that nothing \
        tests it. To list the tests that call it, labeled or not:

            mix pluck.callers #{Pluck.quoted(function)}\
        """)
    end
  end

  @spec usage() :: no_return()
  defp usage, do: Mix.raise(~s(usage: mix pluck.tests "Module.function/arity" or "Module"))
end
