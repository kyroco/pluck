defmodule Pluck.Application do
  @moduledoc false
  # Starts with the first app under test, so a plain `mix test --only` for a label no test carries
  # fails. Mix alone fails it in a single app and passes it from the top of an umbrella.
  use Application

  @function ~r"^.+\..+/\d+$"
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
          text =~ @function or text =~ @module,
          not carried?(tag),
          do: text

    if asked != [] do
      Enum.each(asked, &IO.puts(:stderr, message(&1)))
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

  defp message(name) do
    function = if name =~ @function, do: name, else: "#{name}.function/arity"

    """

    No test in this run is labeled as checking #{name}. That means nobody has looked yet, not \
    that nothing tests it. To list the tests that call it, labeled or not:

        mix pluck.callers "#{function}"
    """
  end
end
