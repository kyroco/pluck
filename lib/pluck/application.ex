defmodule Pluck.Application do
  @moduledoc false
  # Starts with the first app under test, so a plain `mix test --only` for a label no test carries
  # fails. Mix alone fails it in a single app and passes it from the top of an umbrella.
  use Application

  @function ~r"^.+\..+/\d+$"
  @call ~r"^.+\..+\(.*\)$"
  @module ~r/^[A-Z]\w*(\.[A-Z]\w*)*$/u

  @impl true
  def start(_type, _args) do
    System.at_exit(&fail_unlabeled/1)
    Supervisor.start_link([], strategy: :one_for_one)
  end

  defp fail_unlabeled(status) do
    asked =
      for tag <- Application.get_env(:ex_unit, :include, []),
          is_atom(tag),
          text = Atom.to_string(tag),
          text =~ @function or text =~ @call or text =~ @module,
          not carried?(tag),
          do: text

    # Mix splits what it is given at the first colon, so a label with an atom in it arrives as two.
    split =
      for {tag, value} <- Application.get_env(:ex_unit, :include, []),
          is_binary(value),
          {:ok, label} <- [Pluck.parse("#{tag}:#{value}")],
          do: Pluck.name(Pluck.mfa(label))

    if asked != [] or split != [] do
      Enum.each(asked, &IO.puts(:stderr, message(&1)))
      Enum.each(split, &IO.puts(:stderr, split_message(&1)))
      exit({:shutdown, max(status, 1)})
    end
  end

  # A label is a tag, so this finds both a label and a tag of the project's own, such as `:AWS`.
  defp carried?(tag) do
    Enum.any?(:code.all_loaded(), fn {module, _} ->
      function_exported?(module, :__ex_unit__, 0) and
        Enum.any?(module.__ex_unit__().tests, &is_map_key(&1.tags, tag))
    end)
  end

  defp split_message(name) do
    """

    `mix test --only` splits a label at its first colon, so it can't find one with an atom in it. To \
    run the tests for every value of the function:

        mix test --only "#{name}"
    """
  end

  defp message(name) do
    function = if name =~ @module, do: "#{name}.function/arity", else: name

    """

    No test in this run is labeled as checking #{name}. That means nobody has looked yet, not \
    that nothing tests it. To list the tests that call it, labeled or not:

        mix pluck.callers #{Pluck.quoted(function)}
    """
  end
end
