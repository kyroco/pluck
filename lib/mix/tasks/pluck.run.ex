defmodule Mix.Tasks.Pluck.Run do
  @moduledoc false
  # `mix test` for Pluck.Run, with Pluck loaded first. An app without Pluck may not have it on its
  # code path, and ExUnit says nothing about a formatter it cannot find.
  use Mix.Task

  @impl true
  def run(args) do
    Application.load(:pluck)
    Enum.each(Application.spec(:pluck, :modules), &Code.ensure_loaded!/1)
    Mix.Task.run("test", args)
  end
end
