defmodule Mix.Tasks.Pluck.Callers do
  @shortdoc "Runs tests and lists those that call a function"
  @moduledoc """
  Runs tests and lists those that call a function, labeled or not.

      mix pluck.callers "Shop.Cart.total/1"
      mix pluck.callers "Shop.Cart.total/1" test/shop/cart_test.exs --include slow
      mix pluck.callers 'ShopWeb.CartLive.handle_event("add", _, _)'

  Everything after the function goes to `mix test`, so any set of tests can be searched. A test
  that `mix test` leaves out is not run, and so is not listed.
  """
  use Mix.Task

  @impl true
  def run([function | args]) do
    mfa =
      case Pluck.parse(function) do
        {:ok, mfa} -> mfa
        :error -> usage()
      end

    args = args ++ ["--formatter", "ExUnit.CLIFormatter"]
    {status, found} = Pluck.Run.collect(Pluck.Callers, args, {:function, mfa})

    if :function_exists not in found,
      do: Mix.raise("no app in this run has a function #{Pluck.name(Pluck.mfa(mfa))}")

    report(mfa, for({:test, test} <- found, do: test))
    report_no_test(Enum.count(found, &match?({:no_test, _}, &1)))
    Pluck.Run.report_lost(found)
    if status != 0, do: exit({:shutdown, status})
  end

  def run([]), do: usage()

  defp report(mfa, tests) do
    lines =
      for test <- Enum.sort_by(tests, &{&1.file, &1.line, &1.name}) do
        "  #{Pluck.Run.where(test)}#{if mfa in test.labels, do: " (labeled)"}"
      end

    heading = "\nTests that call #{Pluck.name(mfa)}: #{length(lines)}"
    Mix.shell().info(Enum.join([heading | lines], "\n"))
  end

  defp report_no_test(0), do: :ok

  defp report_no_test(count) do
    Mix.shell().info(
      "\nProcesses that called it and belong to no one test, such as a setup_all or a server " <>
        "that outlives the tests: #{count}"
    )
  end

  @spec usage() :: no_return()
  defp usage,
    do: Mix.raise(~s(usage: mix pluck.callers "Module.function/arity" [mix test options]))
end
