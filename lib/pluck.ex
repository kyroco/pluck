defmodule Pluck do
  @moduledoc """
  A label on a test that names the function it is there to check.

      use ExUnit.Case, async: true
      use Pluck

      checks &Shop.Cart.total/1
      test "an empty cart costs nothing" do
        assert Shop.Cart.total([]) == 0
      end

  The test fails if neither it nor a process working for it calls the function, or if the
  function does not exist. A test that checks two functions has two `checks` lines.
  """

  @doc false
  defmacro __using__(_opts) do
    quote do
      import Pluck, only: [checks: 1, unlabeled: 1]
      setup context, do: Pluck.Watch.start(context)
      Pluck.watch_first(__MODULE__)
    end
  end

  @doc false
  # Moves the setup that `use Pluck` just added before those above it, such as a shared case's, so
  # that their calls count too. ExUnit keeps the names of a module's setups in this attribute, the
  # last one first. If a later version doesn't, Pluck's setup stays where it was written.
  def watch_first(module) do
    case Module.get_attribute(module, :ex_unit_setup) do
      [ours | [_ | _] = above] -> Module.put_attribute(module, :ex_unit_setup, above ++ [ours])
      _ -> :ok
    end
  end

  @doc """
  Labels the next test with the function it checks, written `&Module.function/arity`.

  A function that does many jobs, such as `handle_event/3`, can be named with the values that pick
  one of them, written like the call:

      checks SignupLive.handle_event("register", _, _)
      checks Page.handle_info({:saved, _}, _)

  Each argument is a plain value, a tuple of them, or `_` for any value.
  """
  defmacro checks({{:., _, [module, function]}, _, args}) when is_atom(function) do
    above_a_test!(:checks, __CALLER__)
    args = Enum.map(args, &value(&1, __CALLER__))

    quote do:
            @tag(
              Pluck.__label__({unquote(module), unquote(function), unquote(Macro.escape(args))})
            )
  end

  defmacro checks(function) do
    above_a_test!(:checks, __CALLER__)
    quote do: @tag(Pluck.__label__(unquote(function)))
  end

  @doc """
  Says why the next test names no function, so that nobody has to look again.

      unlabeled "scans the source files for a table name"

  It is for a test that checks no function, or one whose call Pluck can't see.
  """
  defmacro unlabeled(reason) do
    above_a_test!(:unlabeled, __CALLER__)
    quote do: @tag(Pluck.__unlabeled__(unquote(reason)))
  end

  # A test file may have a helper with the name of a label.
  defp above_a_test!(_name, %{function: nil}), do: :ok

  defp above_a_test!(name, env) do
    raise CompileError,
      file: env.file,
      line: env.line,
      description:
        "#{name} goes above a test, and this one is inside a function or a test. If you meant " <>
          "a helper of your own called #{name}, give it another name"
  end

  @doc false
  def __unlabeled__(reason) do
    unless is_binary(reason) and String.trim(reason) != "" do
      raise ArgumentError,
            "unlabeled takes the reason why the test names no function, got: #{inspect(reason)}"
    end

    [{:"pluck unlabeled", {__MODULE__, :unlabeled, reason}}]
  end

  @doc false
  def reason(tags) do
    with {__MODULE__, :unlabeled, reason} <- tags[:"pluck unlabeled"], do: reason
  end

  # A label is {module, function, arity}, or {module, function, arguments} when it names values, with
  # `:_` for any. Its names are tags of their own, so plain `mix test --only` finds them. The label
  # itself sits under a tag beside them, since a test may name a function and one of its events.
  @doc false
  def __label__({module, function, args}) when is_atom(module) and is_list(args) do
    label =
      if Enum.all?(args, &(&1 == :_)),
        do: {module, function, length(args)},
        else: {module, function, args}

    names = Enum.uniq([name(label), name(mfa(label)), name(module)])

    [{String.to_atom("pluck " <> name(label)), {__MODULE__, label}}] ++
      for(name <- names, do: {String.to_atom(name), true})
  end

  def __label__(function) do
    info = is_function(function) && Function.info(function)

    unless info && info[:type] == :external do
      raise ArgumentError,
            "checks takes a function written &Module.function/arity, or a call such as " <>
              "Module.function(\"value\", _), got: #{inspect(function)}"
    end

    __label__({info[:module], info[:name], List.duplicate(:_, info[:arity])})
  end

  @doc false
  def labels(tags), do: for({_tag, {__MODULE__, label}} <- tags, do: label)

  @doc false
  def mfa({module, function, args}) when is_list(args), do: {module, function, length(args)}
  def mfa(mfa), do: mfa

  # `:lists` is written without its colon, because `--only` splits a filter at a colon.
  @doc false
  def name({module, function, args}) when is_list(args),
    do: "#{name(module)}.#{function}(#{Enum.map_join(args, ", ", &written/1)})"

  def name({module, function, arity}), do: "#{name(module)}.#{function}/#{arity}"
  def name(module), do: module |> inspect() |> String.trim_leading(":")

  # As a shell needs it: a label with a string in it goes in single quotes.
  @doc false
  def quoted(name), do: if(name =~ ~s("), do: "'#{name}'", else: ~s("#{name}"))

  defp written(:_), do: "_"

  defp written(tuple) when is_tuple(tuple),
    do: "{#{tuple |> Tuple.to_list() |> Enum.map_join(", ", &written/1)}}"

  defp written(value), do: inspect(value)

  @doc false
  def parse(text) do
    case Regex.run(~r"^:?(.+)\.([^.]+)/(\d+)$", text) do
      [_, module, function, arity] ->
        module =
          if module =~ ~r/^[A-Z]/, do: Module.concat([module]), else: String.to_atom(module)

        {:ok, {module, String.to_atom(function), String.to_integer(arity)}}

      nil ->
        parse_call(Code.string_to_quoted(text))
    end
  end

  defp parse_call({:ok, {{:., _, [module, function]}, _, [_ | _] = args}}) do
    module = with {name, _, nil} <- module, do: name

    [{_, {__MODULE__, label}} | _] =
      __label__({value(module, nil), function, Enum.map(args, &value(&1, nil))})

    {:ok, label}
  rescue
    ArgumentError -> :error
  end

  defp parse_call(_other), do: :error

  # What an argument of a label stands for. Maps and structs are left out: a label says which job a
  # function did, and one that matched inside its data would be a test of its own.
  defp value({:_, _, context}, _env) when is_atom(context), do: :_
  defp value({:__aliases__, _, parts}, nil), do: Module.concat(parts)
  defp value({:__aliases__, _, _} = alias, env), do: Macro.expand(alias, env)
  defp value({:{}, _, values}, env), do: values |> Enum.map(&value(&1, env)) |> List.to_tuple()
  defp value({one, two}, env), do: {value(one, env), value(two, env)}
  defp value(plain, _env) when is_binary(plain) or is_atom(plain) or is_number(plain), do: plain

  defp value(other, _env) do
    raise ArgumentError,
          "checks takes a plain value, a tuple of them or _ for each argument, got: " <>
            Macro.to_string(other)
  end
end
