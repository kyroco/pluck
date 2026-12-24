defmodule Mix.Tasks.Pluck.Tests do
  @shortdoc "Lists the tests labeled for a function or a module"
  @moduledoc """
  Lists the tests labeled for a function or a module, and runs none of them.

      mix pluck.tests "Shop.Cart.total/1"
      mix pluck.tests "Shop.Cart"
      mix pluck.tests 'ShopWeb.CartLive.handle_event("add", _, _)'

  With no function, or with a folder of tests, it shows the functions with the most tests, which is
  where repeats hide, the labels on a function that only calls another one, and how many tests have
  no label:

      mix pluck.tests
      mix pluck.tests apps/shop/test

  For one function it loads only the test files whose text has a label with the function's name, so it is quick in a
  large umbrella. When no file has one, it loads them all before it says there is none.
  """
  use Mix.Task
  import Pluck.Report

  @shown 10

  @impl true
  def run(args) do
    if Enum.all?(args, &File.exists?/1), do: all(args), else: labeled(args)
  end

  defp every_test(paths) do
    apps = Map.keys(Mix.Project.apps_paths() || %{Mix.Project.config()[:app] => "."})

    tests =
      Pluck.Listing |> collect(["--dry-run" | paths], {:every, apps}) |> Enum.filter(&is_map/1)

    if tests == [], do: Mix.raise("there are no tests here")
    Enum.sort_by(tests, &{&1.file, &1.line, &1.name})
  end

  defp all(paths) do
    tests = every_test(paths)

    functions =
      for(test <- tests, function <- test.functions, do: {function, test.file})
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
      |> Enum.sort_by(fn {function, files} -> {-length(files), Pluck.name(function)} end)

    most =
      for {function, files} <- functions,
          do:
            "#{Pluck.name(function)}: #{count(files, "test")} in #{count(Enum.uniq(files), "file")}"

    passes =
      for test <- tests,
          {from, to} <- test.passes,
          do: "#{Pluck.Run.where(test)}: #{Pluck.name(from)} only calls #{Pluck.name(to)}"

    why =
      for test <- tests,
          test.labels == [],
          test.reason,
          do: "#{Pluck.Run.where(test)}: #{test.reason}"

    neither = for test <- tests, test.labels == [], !test.reason, do: Pluck.Run.where(test)

    lists = fn shown ->
      [
        section("Functions with the most tests, where repeats hide", most, shown),
        section(
          "Labels on a function that only calls another, which may be the one to name",
          passes,
          shown
        )
      ]
    end

    file = Path.join(Mix.Project.build_path(), "pluck_tests.txt")
    File.mkdir_p!(Path.dirname(file))

    rest = [
      section("Tests that say why they name no function", why, :all),
      section("Tests with neither", neither, :all)
    ]

    File.write!(file, [lists.(:all) | rest])

    Mix.shell().info([
      "Tests: #{length(tests)}. They name #{count(functions, "function")}. ",
      "#{length(why)} #{if length(why) == 1, do: "says why it names", else: "say why they name"} none, ",
      "and #{length(neither)} #{if length(neither) == 1, do: "has", else: "have"} neither.\n",
      lists.(@shown),
      "\nAll of them, and the tests with no label: #{Path.relative_to_cwd(file)}"
    ])
  end

  defp collect(formatter, args, given) do
    case Pluck.Run.collect(formatter, args, given, quiet: true) do
      {0, found} -> found
      {_status, _found} -> Mix.raise("the tests could not be listed, see above")
    end
  end

  defp labeled([given]) do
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

  defp labeled(_args), do: usage()

  defp files(text) do
    for app <- Map.values(Mix.Project.apps_paths() || %{app: "."}),
        file <- Path.wildcard(Path.join(app, "test/**/*_test.exs")),
        source = File.read!(file),
        source =~ "checks" and source =~ text,
        do: Path.relative_to(file, "./")
  end

  defp list(asked, files), do: collect(Pluck.Listing, ["--dry-run" | files], {:label, asked})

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
  defp usage,
    do:
      Mix.raise(
        ~s(usage: mix pluck.tests ["Module.function/arity" or "Module" or a folder of tests])
      )
end
