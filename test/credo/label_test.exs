defmodule Pluck.Credo.LabelTest do
  use Credo.Test.Case, async: true

  setup_all do
    {:ok, _} = Application.ensure_all_started(:credo)
    Code.require_file("credo/label.ex")
    :ok
  end

  defp lines(source, params \\ [], file \\ "test/shop/cart_test.exs") do
    source
    |> to_source_file(file)
    |> run_check(Pluck.Credo.Label, params)
    |> Enum.map(& &1.line_no)
    |> Enum.sort()
  end

  @source ~S'''
  defmodule Shop.CartTest do
    use ExUnit.Case, async: true
    use Pluck

    checks &Shop.Cart.total/1
    @tag :slow
    test "labeled", do: :ok
    test "bare", do: :ok

    unlabeled "reads a file"
    test "has a reason", do: :ok

    describe "a cart" do
      checks CartLive.handle_event("add", _, _)
      test "labeled", do: :ok

      test "bare" do
        assert test(1)
      end
    end

    for n <- 1..2 do
      test "bare #{n} times", do: :ok

      checks &Shop.Cart.total/1
      test "labeled #{n}", do: :ok
    end

    property "bare", do: :ok

    checks &Shop.Cart.total/1
    feature "labeled", do: :ok
    test "bare, after a label that is not its own", do: :ok

    defp test(n), do: n
  end
  '''

  test "a test with neither a label nor a reason is named by its line" do
    assert lines(@source) == [8, 17, 23, 29, 33]
    assert lines(@source, tests: [:test, :feature]) == [8, 17, 23, 33]
    assert lines(@source, labels: [:unlabeled, :checks, :describe]) == [8, 23, 33]
    assert lines(@source, [], "test/support/cases.exs") == []
  end

  @tag :tmp_dir
  test "a test from before is left alone", %{tmp_dir: folder} do
    old = Path.join(folder, "old.txt")

    File.write!(old, """
    Shop.CartTest test a cart bare
    Shop.CartTest test bare 1 times
    Shop.CartTest test bare 2 times
    Shop.OtherTest test bare
    """)

    assert lines(@source, old_tests: old) == [8, 29, 33]
  end
end
