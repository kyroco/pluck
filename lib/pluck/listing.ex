defmodule Pluck.Listing do
  @moduledoc false
  # An ExUnit formatter that collects every test of a dry run that has one of the project's chosen
  # tags, including the tests that the project leaves out.
  use GenServer

  @impl true
  def init(_opts) do
    Pluck.Run.add([:started])
    {:ok, Mix.Project.config()[:app]}
  end

  def chosen, do: List.wrap(Application.get_env(:pluck, :one_file_per_function, []))

  @impl true
  def handle_cast({:module_finished, module}, app), do: add(module.tests, app)

  def handle_cast({:test_finished, %{state: {left_out, _}} = test}, app)
      when left_out in [:excluded, :skipped],
      do: add([test], app)

  def handle_cast(_event, app), do: {:noreply, app}

  defp add(tests, app) do
    Pluck.Run.add(
      for test <- tests, Enum.any?(chosen(), &tagged?(test.tags, &1)) do
        test |> Pluck.Run.describe() |> Map.put(:app, app)
      end
    )

    {:noreply, app}
  end

  defp tagged?(tags, {key, value}), do: Map.fetch(tags, key) == {:ok, value}
  defp tagged?(tags, key), do: Map.has_key?(tags, key)
end
