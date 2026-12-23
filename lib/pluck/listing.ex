defmodule Pluck.Listing do
  @moduledoc false
  # An ExUnit formatter that collects tests of a dry run, including the tests that the project
  # leaves out: those with one of the project's chosen tags, or those labeled for one function or
  # module.
  use GenServer

  @impl true
  def init(_opts) do
    Pluck.Run.add([:started])
    app = Mix.Project.config()[:app]

    case Pluck.Run.given() do
      :chosen ->
        {:ok, {app, fn test -> Enum.any?(chosen(), &tagged?(test.tags, &1)) end}}

      {:label, asked} ->
        if Pluck.Functions.exists?(asked), do: Pluck.Run.add([:function_exists])
        {:ok, {app, &labeled?(&1, asked)}}
    end
  end

  def chosen, do: List.wrap(Application.get_env(:pluck, :one_file_per_function, []))

  @impl true
  def handle_cast({:module_finished, module}, state), do: add(module.tests, state)

  def handle_cast({:test_finished, %{state: {left_out, _}} = test}, state)
      when left_out in [:excluded, :skipped],
      do: add([test], state)

  def handle_cast(_event, state), do: {:noreply, state}

  defp add(tests, {app, wanted?} = state) do
    Pluck.Run.add(
      for test <- tests, wanted?.(test), do: test |> Pluck.Run.describe() |> Map.put(:app, app)
    )

    {:noreply, state}
  end

  defp labeled?(test, {_, _, args} = label) when is_list(args),
    do: label in Pluck.labels(test.tags)

  # A label that names one event of the function is a label for the function too.
  defp labeled?(test, {_, _, _} = mfa) do
    full = Pluck.Functions.full(mfa)
    Enum.any?(Pluck.labels(test.tags), &(&1 |> Pluck.mfa() |> Pluck.Functions.full() == full))
  end

  defp labeled?(test, module), do: Enum.any?(Pluck.labels(test.tags), &(elem(&1, 0) == module))

  defp tagged?(tags, {key, value}), do: Map.fetch(tags, key) == {:ok, value}
  defp tagged?(tags, key), do: Map.has_key?(tags, key)
end
