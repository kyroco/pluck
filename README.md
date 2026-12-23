# Pluck

Pluck identifies and tracks which tests check which function in an Elixir project. It was built for projects that use agentic flows, and it is just as useful for development teams.

It exists because AI agents tend to add unnecessary tests and duplicate tests, and have no real way to tell whether a particular function has already been tested. Neither Mix nor code search can tell them, for reasons [explained below](#why-existing-tools-cannot-tell-you).

With Pluck, a test names the function it checks, and fails if it never calls that function. The name can be trusted, so an agent or a developer can look up the tests for a function before writing another one.

## Contents

- [Quick look](#quick-look)
- [Why existing tools cannot tell you](#why-existing-tools-cannot-tell-you)
- [Installation](#installation)
- [Using Pluck with AI agents](#using-pluck-with-ai-agents)
- [Label a test](#label-a-test)
  - [Private functions](#private-functions)
  - [Functions with default arguments](#functions-with-default-arguments)
- [Run the tests for a function](#run-the-tests-for-a-function)
- [Find the tests that call a function](#find-the-tests-that-call-a-function)
- [Keep the tests for a function in one file](#keep-the-tests-for-a-function-in-one-file)
- [Limits](#limits)
- [Contributing](#contributing)
- [License](#license)

## Quick look

```elixir
defmodule Shop.CartTest do
  use ExUnit.Case, async: true
  use Pluck

  checks &Shop.Cart.total/1

  test "an empty cart costs nothing" do
    assert Shop.Cart.total([]) == 0
  end
end
```

| To do this | Use |
| -- | -- |
| Name the function a test checks | `checks &Shop.Cart.total/1` |
| Run the tests that check a function | `mix test --only "Shop.Cart.total/1"` |
| List every test that calls a function, labeled or not | `mix pluck.callers "Shop.Cart.total/1"` |
| Refuse new tests with no label, or in a second file | `mix pluck.check` |

Pluck is a test dependency only, so it never ships in a release. It is below version 1.0, and its interface may still change.

## Why existing tools cannot tell you

Take a small shop where two functions depend on a third:

```elixir
defmodule Shop.Cart do
  def total(prices), do: Enum.sum(prices)
end

defmodule Shop.Checkout do
  def receipt(prices), do: "You paid #{Shop.Cart.total(prices)}"
end

defmodule Shop.Invoice do
  # The module is chosen at run time, as adapters and behaviours are.
  def amount(prices) do
    pricing = Application.get_env(:shop, :pricing, Shop.Cart)
    pricing.total(prices)
  end
end
```

Each module has one test, and all three tests run `Shop.Cart.total/1`. An agent about to add a test for it needs to know that. Here is what it gets from the tools it already has:

- **Text search** finds only the cart's own test. The other two tests never contain the words `Cart.total`, because they reach it through `Shop.Checkout` and `Shop.Invoice`.
- **`mix xref callers`** reads the compiler's record of which files use which modules. It accepts a module and not a function, so `mix xref callers Shop.Cart.total/1` is an error. For `Shop.Cart` it lists `checkout.ex` and `invoice.ex`, and no tests, because test files are scripts that Mix doesn't compile into the project.
- **`mix test --cover`** reports 100% for `Shop.Cart`. It adds up the lines that the whole run executed, so it says that something ran the function, and not which test did. An agent can't tell from it whether a test checks the function or only passed through.
- **`mix test --stale`** works on files and modules. Change any function in `Shop.Cart`, even one that no test uses, and it runs every test file that refers to the module, directly or through other modules. That is useful for deciding what to run again, but it doesn't say which tests check `total/1`.
- **Code indexes and language servers** read the source without running it. They can follow the call in `Shop.Checkout`. They lose track at `pricing.total(prices)`, because the source doesn't say which module that is, and the same goes for messages between processes.
- **A tag or a naming convention**, such as `@tag checks: "Shop.Cart.total/1"`, is only text. Nothing fails when it is wrong, so it stops being true as soon as someone changes the test or renames the function.

These tools leave out one of two facts. Reading the source doesn't show what a test calls when it runs, and running the tests doesn't show what a test is there to check. Only the author of the test knows the second one.

Pluck records both. It watches the calls while each test runs, using the Erlang VM's own tracing, so it also sees the calls that the source doesn't show. The few it can't see are listed under [Limits](#limits). `mix pluck.callers` lists all three tests. The `checks` label states what the test is there for, and because Pluck watches the calls, a label for a function that the test never calls fails the test.

## Installation

Pluck requires Elixir 1.20 or later. Its tests pass on Elixir 1.20 with Erlang/OTP 27 and 29, and on Elixir 1.21.0-rc.0 with Erlang/OTP 29.

Add it to `mix.exs`. In an umbrella, add it to each app that has labeled tests.

```elixir
def deps do
  [
    {:pluck, "~> 0.1.0", only: :test}
  ]
end
```

`mix pluck.callers` and `mix pluck.check` have to run in the test environment. Set that in `mix.exs`, or in the top `mix.exs` of an umbrella:

```elixir
def cli do
  [preferred_envs: ["pluck.check": :test, "pluck.callers": :test]]
end
```

In an umbrella, every app has to get Pluck from the same place. If one app takes it from Hex and another uses a copy inside the umbrella, Mix stops with `Dependencies have diverged`.

To keep `mix format` from adding parentheses to `checks`, add this to `.formatter.exs`:

```elixir
locals_without_parens: [checks: 1]
```

## Using Pluck with AI agents

An agent only looks for existing tests if its instructions tell it to. Add something like this to the file your agent reads, such as `AGENTS.md` or `CLAUDE.md`:

```markdown
Before you write a test for a function:

1. Run `mix test --only "Module.function/arity" --dry-run` to list the tests that check it.
   In an umbrella, add the app's test folder, such as `apps/shop/test`. Read the list and not the
   exit status, which can be 1 even when tests are found.
2. If none are labeled, run `mix pluck.callers "Module.function/arity"`, read the tests it lists,
   and label the ones that are there to check the function.
3. Write a new test only for behavior that none of them covers. Label it, and put it in the same
   file as the others.
```

Run `mix pluck.check` in CI to refuse new tests that ignore those instructions. It covers the tests you select by tag, as described in [Keep the tests for a function in one file](#keep-the-tests-for-a-function-in-one-file).

## Label a test

Put `use Pluck` after `use ExUnit.Case`, and a `checks` line above the test. A test that checks two functions gets two `checks` lines.

A test fails when it never calls a function it names:

```text
1) test an empty cart costs nothing (Shop.CartTest)
   test/shop/cart_test.exs:7
   This test is labeled as checking Shop.Cart.total/1, and never called it.
```

It also fails when the function doesn't exist, so renaming a function exposes every label that still uses the old name.

A call counts when it comes from the test, from its `setup`, or from a process working for the test, such as a task, a LiveView page or a process started with `start_supervised`. A call from another test running at the same time doesn't count.

Name the function that makes the decision being tested, not the page or endpoint that leads to it.

A label can use an alias, which also keeps Credo's strict mode from asking for one. The next two examples test this module:

```elixir
defmodule Shop.Shipping do
  def cost(weight, opts \\ []), do: weight * rate(opts[:country] || "US")

  defp rate("US"), do: 2
  defp rate(_country), do: 5
end
```

### Private functions

The decision is often made in a private function. A test can't call `rate/1`, but it can name it. The label passes because `Shipping.cost` calls `rate/1` while the test runs:

```elixir
defmodule Shop.ShippingTest do
  use ExUnit.Case, async: true
  use Pluck

  alias Shop.Shipping

  checks &Shipping.cost/1

  test "the cost grows with the weight" do
    assert Shipping.cost(3) == 6
  end

  checks &Shipping.rate/1

  test "shipping abroad has a higher rate" do
    assert Shipping.cost(1, country: "FR") > Shipping.cost(1)
  end
end
```

The other commands accept private functions too. Both tests call `rate/1`, and the label shows which one is there to check it:

```sh
mix pluck.callers "Shop.Shipping.rate/1"
```

```text
Tests that call Shop.Shipping.rate/1: 2
  test/shop/shipping_test.exs:9 test the cost grows with the weight
  test/shop/shipping_test.exs:15 test shipping abroad has a higher rate (labeled)
```

### Functions with default arguments

Elixir compiles `cost(weight, opts \\ [])` into two functions, `cost/1` and `cost/2`. Name the one your test calls. This test passes the options, so it calls `cost/2`, and its label is wrong:

```elixir
checks &Shipping.cost/1

test "shipping to France costs more" do
  assert Shipping.cost(1, country: "FR") == 5
end
```

The failure says which one it called:

```text
1) test shipping to France costs more (Shop.AbroadTest)
   test/shop/abroad_test.exs:9
   This test is labeled as checking Shop.Shipping.cost/1, and never called it. It called Shop.Shipping.cost/2.
```

`mix test --only` needs the same exact name, so look for both `cost/1` and `cost/2`, or use `mix test --only "Shop.Shipping"` for the whole module.

## Run the tests for a function

Labels work with plain `mix test`:

```sh
mix test --only "Shop.Cart.total/1"             # the tests for one function
mix test --only "Shop.Cart"                     # the tests for a whole module
mix test --only "Shop.Cart.total/1" --dry-run   # list them without running them
```

The dry run lists each test by file and line:

```text
Tests that would be executed:
test/shop/cart_test.exs:7
All tests have been excluded.

Result: 0 tests, 2 excluded
The --only option was given to "mix test" but no test was executed
```

The last line is from Mix, and means that a dry run executes nothing. Outside an umbrella, Mix also exits with status 1 for that reason, even though it found the test.

From the top of a large umbrella, Mix goes through every app to find the tests. Name the app's test folder to search only that app:

```sh
mix test apps/shop/test --only "Shop.Cart.total/1" --dry-run
```

This lets an agent run the tests for the code it changed instead of the whole suite. Use the module's full name, even where the test uses an alias. Write an Erlang function without its colon, as in `lists.sum/1`.

If no test is labeled for the function, the run fails and says what to do next, including from the top of an umbrella, where Mix alone would pass:

```text
No test in this run is labeled as checking Shop.Checkout.receipt/1. That means nobody has looked yet, not that nothing tests it. To list the tests that call it, labeled or not:

    mix pluck.callers "Shop.Checkout.receipt/1"
```

## Find the tests that call a function

`mix pluck.callers` runs your tests and lists the ones that call a function, whether they are labeled or not. It needs no changes to the tests, so it works on an existing project from the first day.

In the shop above, it finds the checkout test and the invoice test, which never mention `Shop.Cart`:

```sh
mix pluck.callers "Shop.Cart.total/1"
```

```text
Tests that call Shop.Cart.total/1: 3
  test/shop/cart_test.exs:7 test an empty cart costs nothing (labeled)
  test/shop/checkout_test.exs:4 test the receipt says what you paid
  test/shop/invoice_test.exs:3 test the invoice shows the amount
```

A test that calls a function isn't always there to check it. The second test above checks the receipt, not the total. Read the list, and label only the tests that check the function.

Arguments after the function go to `mix test`, so you can narrow the search or include tests that are normally left out:

```sh
mix pluck.callers "Shop.Cart.total/1" test/shop --include slow
```

Tests that didn't run are not listed. A test that failed may be missing, because it may have stopped before the call.

## Keep the tests for a function in one file

Duplicate tests are easier to spot when every test for a function is in the same file. `mix pluck.check` enforces that for the tests you select, using tags you already have:

```elixir
# config/test.exs
config :pluck, one_file_per_function: [topic: :money]
```

The list accepts tags with a value, as above, or without one, as in `[:contract]`. A test is covered when it has any of them. Every covered test must name a function, and within each app the covered tests that name the same function must be in one file.

Existing tests are exempt. Record them once, when you turn the check on, and commit the file it writes:

```sh
mix pluck.check --write-old-tests
```

From then on, run the check from the same folder, locally and in CI:

```sh
mix pluck.check
```

It loads the tests without running them, and tells you where a misplaced test belongs:

```text
** (Mix) Pluck refused 1:

  test/shop/discount_test.exs:8 test two prices are added
    checks Shop.Cart.total/1, whose tests are in test/shop/cart_test.exs. It belongs there.
```

The file it names is the one that has an old test for the function. If there is none, it is the file that had a test for it first, according to `git blame`, and if git can't tell, the file with the most of them. CI services often make a shallow clone, which has no history to read. Fetch the full history if you want the check to name the right file:

```yaml
- uses: actions/checkout@v7
  with:
    fetch-depth: 0
- run: mix pluck.check
```

A function with a default argument counts as one function here. A test labeled `cost/2` belongs in the same file as the tests labeled `cost/1`. For a private function, each arity counts separately.

A test is identified by its module and name. An old test that is renamed or moved to another module counts as new. Moving a whole module to another file changes nothing.

## Limits

A label proves that a test calls the function. It doesn't prove that the test checks the right thing.

Pluck doesn't see:

- A call made directly to a database function, or to anything else outside the Erlang VM.
- A call from a very short process started by a supervisor, if the process ends before Pluck can ask who it was working for.
- A call from a server that was running before the test, unless the server says who it is working for. `Task` and LiveView do.
- A call made in `setup_all`, or in a `setup` that comes before `use Pluck`.
- A call that the compiler inlined.

## Contributing

Bug reports and ideas are welcome in the [issues](https://github.com/kyroco/pluck/issues). The [contributing guide](https://github.com/kyroco/pluck/blob/main/CONTRIBUTING.md) covers running the tests and sending a pull request.

## License

Apache License 2.0. See [LICENSE](LICENSE).
