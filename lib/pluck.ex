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
      import Pluck, only: [checks: 1]
      setup context, do: Pluck.Watch.start(context)
    end
  end

  @doc "Labels the next test with the function it checks, written `&Module.function/arity`."
  defmacro checks(function) do
    quote do: @tag(Pluck.__label__(unquote(function)))
  end

  # The names are tags of their own, so plain `mix test --only` finds them. ExUnit turns a tag's
  # value into text for some filters, which a function does not survive, so the value is a tuple
  # under a tag that is only ever asked for by its name.
  @doc false
  def __label__(function) do
    info = is_function(function) && Function.info(function)

    unless info && info[:type] == :external do
      raise ArgumentError,
            "checks takes a function written &Module.function/arity, got: #{inspect(function)}"
    end

    {module, _, _} = mfa = {info[:module], info[:name], info[:arity]}
    tags = [{String.to_atom(name(mfa)), {__MODULE__, mfa}}, {String.to_atom(name(module)), true}]
    # Kept for the end of the run, when Pluck.Application asks which labels were there.
    for {tag, _} <- tags, do: :persistent_term.put({__MODULE__, tag}, true)
    tags
  end

  @doc false
  def labeled?(tag), do: :persistent_term.get({__MODULE__, tag}, false)

  @doc false
  def labels(tags), do: for({_tag, {__MODULE__, mfa}} <- tags, do: mfa)

  # `:lists` is written without its colon, because `--only` splits a filter at a colon.
  @doc false
  def name({module, function, arity}), do: "#{name(module)}.#{function}/#{arity}"
  def name(module), do: module |> inspect() |> String.trim_leading(":")

  @doc false
  def parse(text) do
    case Regex.run(~r"^:?(.+)\.([^.]+)/(\d+)$", text) do
      [_, module, function, arity] ->
        module =
          if module =~ ~r/^[A-Z]/, do: Module.concat([module]), else: String.to_atom(module)

        {:ok, {module, String.to_atom(function), String.to_integer(arity)}}

      nil ->
        :error
    end
  end
end
