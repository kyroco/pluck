defmodule Pluck.Credo.Label do
  @moduledoc false
  # A rule for Credo, so that whatever runs Credo already, such as an editor, a hook of an AI agent
  # or CI, also says that a new test has no label. Credo loads this file from the project's
  # `.credo.exs`, so Pluck itself does without Credo.
  use Credo.Check,
    base_priority: :high,
    category: :warning,
    param_defaults: [
      tests: [:test, :property, :feature],
      labels: [:checks, :unlabeled],
      old_tests: "pluck_old_tests.txt"
    ],
    explanations: [
      check: """
      A test names the function it checks, or says why it names none.

          checks &Shop.Cart.total/1
          test "an empty cart costs nothing" do

          unlabeled "reads the config files, and calls no function"
          test "no config file holds a password" do

      Look for a test that checks the function already before you add one:

          mix pluck.tests "Shop.Cart.total/1"
      """,
      params: [
        tests: "What defines a test, for a project with a macro of its own that does.",
        labels: "What counts as a label, for a project with a macro that writes some.",
        old_tests: "The file of `mix pluck.check --write-old-tests`. Its tests are left alone."
      ]
    ]

  @impl Credo.Check
  def run(%SourceFile{filename: filename} = source_file, params) do
    if String.ends_with?(filename, "_test.exs") do
      known = %{
        tests: Params.get(params, :tests, __MODULE__),
        labels: Params.get(params, :labels, __MODULE__),
        module: nil,
        describe: []
      }

      source_file
      |> SourceFile.ast()
      |> bare(known)
      |> without_old(Params.get(params, :old_tests, __MODULE__))
      |> Enum.map(&issue(&1, IssueMeta.for(source_file, params)))
    else
      []
    end
  end

  defp issue(test, meta) do
    format_issue(meta,
      message:
        "This test names no function. Run `mix pluck.tests \"Module.function/arity\"` to see " <>
          "whether another test checks it already. If none does, put " <>
          "`checks &Module.function/arity` above this one, or `unlabeled \"why\"` when there is " <>
          "no function to name.",
      trigger: to_string(test.kind),
      line_no: test.line
    )
  end

  # The tests with no label, in the order they are written. A label goes to the next test, as a tag
  # does.
  defp bare({:__block__, _, lines}, known) do
    {found, _labeled?} =
      Enum.flat_map_reduce(lines, false, fn line, labeled? ->
        case kind(line, known) do
          :label -> {[], true}
          :test when labeled? -> {[], false}
          :test -> {[test(line, known)], false}
          :other -> {inside(line, known), labeled?}
        end
      end)

    found
  end

  defp bare(line, known), do: bare({:__block__, [], [line]}, known)

  defp kind({name, _, [_ | _]}, known) when is_atom(name) do
    cond do
      name in known.labels -> :label
      name in known.tests -> :test
      true -> :other
    end
  end

  defp kind(_line, _known), do: :other

  defp inside({:defmodule, _, [{:__aliases__, _, name}, [{_, body}]]}, known),
    do: bare(body, %{known | module: Module.concat([known.module | name]), describe: []})

  defp inside({:describe, _, [name, [{_, body}]]}, known),
    do: bare(body, %{known | describe: [" " | text(name)]})

  # What a helper calls `test` is none.
  defp inside({name, _, _}, _known) when name in [:def, :defp, :defmacro, :defmacrop], do: []

  # Tests written in a loop or under a condition.
  defp inside({_, _, [_ | _] = args}, known) do
    with blocks when is_list(blocks) <- List.last(args),
         true <- Keyword.keyword?(blocks) do
      for {word, body} <- blocks, word in [:do, :else], found <- bare(body, known), do: found
    else
      _ -> []
    end
  end

  defp inside(_line, _known), do: []

  defp test({kind, meta, [name | _]}, known) do
    module = if known.module, do: [inspect(known.module)], else: [:any]
    name = module ++ [" #{kind}"] ++ known.describe ++ [" "] ++ text(name)
    %{kind: kind, line: meta[:line], name: name}
  end

  # A name with a value in it is known by the text around that.
  defp text(name) when is_binary(name), do: [name]
  defp text({:<<>>, _, parts}), do: Enum.map(parts, &if(is_binary(&1), do: &1, else: :any))
  defp text(_), do: [:any]

  defp without_old([], _file), do: []

  defp without_old(tests, file) do
    case File.read(file) do
      {:ok, old} -> Enum.reject(tests, &(old =~ pattern(&1.name)))
      {:error, _} -> tests
    end
  end

  defp pattern(name) do
    parts = Enum.map_join(name, &if(&1 == :any, do: ".*", else: Regex.escape(&1)))
    Regex.compile!("^#{parts}$", "mu")
  end
end
