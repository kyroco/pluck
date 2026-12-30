# Pluck

Pluck identifies and tracks which tests check which function in an Elixir project. It was built for projects that use agentic flows, and it is just as useful for development teams.

It exists because AI agents tend to add unnecessary tests and duplicate tests, and have no real way to tell whether a particular function has already been tested. Neither Mix nor code search can tell them, for reasons [explained below](#why-existing-tools-cannot-tell-you).

With Pluck, a test names the function it checks, and fails if it never calls that function. The name can be trusted, so an agent or a developer can look up the tests for a function before writing another one.

There is also a [Pluck for Rust](https://github.com/kyroco/pluck-rust).

## Contents

- [Quick look](#quick-look)
- [Why existing tools cannot tell you](#why-existing-tools-cannot-tell-you)
- [Installation](#installation)
- [Using Pluck with AI agents](#using-pluck-with-ai-agents)
- [Label a test](#label-a-test)
  - [Choose the function to name](#choose-the-function-to-name)
  - [Private functions](#private-functions)
  - [Functions with default arguments](#functions-with-default-arguments)
  - [Functions that do many jobs](#functions-that-do-many-jobs)
  - [Tests written in a loop](#tests-written-in-a-loop)
  - [Tests with no function to name](#tests-with-no-function-to-name)
- [List or run the tests for a function](#list-or-run-the-tests-for-a-function)
- [See where repeats hide](#see-where-repeats-hide)
- [Find the tests that call a function](#find-the-tests-that-call-a-function)
- [Map every function to its tests](#map-every-function-to-its-tests)
  - [The saved map](#the-saved-map)
- [Refuse new tests with no label](#refuse-new-tests-with-no-label)
  - [While a test is written](#while-a-test-is-written)
  - [Before it is merged](#before-it-is-merged)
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
| Say why a test names none | `unlabeled "reads the config files"` |
| List the tests that check a function | `mix pluck.tests "Shop.Cart.total/1"` |
| Run the tests that check a function | `mix test --only "Shop.Cart.total/1"` |
| See which functions have the most tests | `mix pluck.tests` |
| List every test that calls a function, labeled or not, from a saved map | `mix pluck.callers "Shop.Cart.total/1"` |
| Map every function in the project to the tests that call it | `mix pluck.itall` |
| Point out a new test with no label as it is written | [a rule for Credo](#while-a-test-is-written) |
| Refuse new tests with no label or reason, or in a second file | `mix pluck.check` |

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
    {:pluck, "~> 0.6.0", only: :test}
  ]
end
```

Pluck's commands have to run in the test environment. Set that in `mix.exs`, or in the top `mix.exs` of an umbrella:

```elixir
def cli do
  [
    preferred_envs: [
      "pluck.callers": :test,
      "pluck.check": :test,
      "pluck.itall": :test,
      "pluck.tests": :test
    ]
  ]
end
```

In an umbrella, every app has to get Pluck from the same place. If one app takes it from Hex and another uses a copy inside the umbrella, Mix stops with `Dependencies have diverged`.

To keep `mix format` from adding parentheses to `checks` and `unlabeled`, add this to `.formatter.exs`:

```elixir
locals_without_parens: [checks: 1, unlabeled: 1]
```

In an umbrella, every app that uses Pluck needs this in a `.formatter.exs` of its own. An app without one gets `checks(&Cart.total/1)` instead, which works the same but looks different from the rest.

## Using Pluck with AI agents

An agent only looks for existing tests if its instructions tell it to. Add something like this to the file your agent reads, such as `AGENTS.md` or `CLAUDE.md`:

```markdown
Before you write a test for a function:

1. Run `mix pluck.tests "Module.function/arity"` to list the tests that check it.
2. If none are labeled, run `mix pluck.callers "Module.function/arity"`, read the tests it lists,
   and label the ones that are there to check the function.
3. Write a new test only for behavior that none of them covers. Label it, and put it in the same
   file as the others.
4. In a label, name the function that makes the decision, even a private one, and not one that
   only passes its input along. The test should fail if the function you name is wrong.
5. If there is no function to name, write `unlabeled "why"` above the test instead.
```

Instructions are easy to skip, so let the tools you already run point out a test that ignores them. See [Refuse new tests with no label](#refuse-new-tests-with-no-label).

## Label a test

Put `use Pluck` after `use ExUnit.Case`, and a `checks` line above the test. A test that checks two functions gets two `checks` lines. If the test has `@tag` lines, put `checks` above them. `mix format` adds an empty line between `checks` and `test`, but not between `checks` and `@tag`.

A test fails when it never calls a function it names:

```text
1) test an empty cart costs nothing (Shop.CartTest)
   test/shop/cart_test.exs:7
   This test is labeled as checking Shop.Cart.total/1, and never called it.
```

It also fails when the function doesn't exist, so renaming a function exposes every label that still uses the old name.

A call counts when it comes from the test, from its `setup` or `on_exit`, or from a process working for the test, such as a task, a LiveView page or a process started with `start_supervised`. A call from another test running at the same time doesn't count.

A label can use an alias, which also keeps Credo's strict mode from asking for one. The next two examples test this module:

```elixir
defmodule Shop.Shipping do
  def cost(weight, opts \\ []), do: weight * rate(opts[:country] || "US")

  defp rate("US"), do: 2
  defp rate(_country), do: 5
end
```

### Choose the function to name

Name the function that makes the decision the test is about, not the page or endpoint that leads to it, and not one that only passes its input along. Ask whether the test would fail if that function were wrong.

Pluck can't answer that for you, because all of those functions run. It does notice the plainest case, a function that does nothing except call another one:

```elixir
def owed(prices), do: Shop.Cart.total(prices)
```

[`mix pluck.tests`](#see-where-repeats-hide) lists the labels on such functions. It is a hint, not an error: the label is right when the test is there to check that `owed/1` calls the right function.

Go by what the test's name promises. If that label then fails, look at the test before you change the label. A test called "the session lasts a month plus a day" may pass because of a value in a settings table, and never reach the function that adds the day.

If you build your project in more than one variant, a label has to hold in each of them. In an umbrella, name only code that the test's own app may use.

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

Elixir compiles `cost(weight, opts \\ [])` into two functions, and `cost/1` only calls `cost/2`. Name `cost/2`, the one with every argument, since it runs however your test calls it. That is also the one `mix pluck.itall` lists. A label with `cost/1` is wrong for a test that passes the options:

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

`mix pluck.tests` finds both, whichever you ask for. `mix test --only` runs only the tests whose label has the exact name you give it.

### Functions that do many jobs

A LiveView handles every event of a page in `handle_event/3`, so a label with that name says little. Name the event as well, by writing the label like the call and without the `&`:

```elixir
checks CartLive.handle_event("add", _, _)

test "adding a product updates the total" do
```

Each argument is a plain value, a tuple of plain values, or `_` for any value. A tuple is how you name a message:

```elixir
checks CartLive.handle_info({:paid, _}, _)
```

The test fails unless the function was called with those values, so a typo in the event's name doesn't go unnoticed:

```text
1) test adding a product updates the total (ShopWeb.CartLiveTest)
   test/shop_web/cart_live_test.exs:9
   This test is labeled as checking ShopWeb.CartLive.handle_event("ad", _, _). It called ShopWeb.CartLive.handle_event/3, but never with those values.
```

The Erlang VM compares the arguments, and Pluck never receives them. A label can't name what is inside a map or a struct, so two tests of the same event with different params get the same label.

The other commands take the same form, in single quotes because of the string. The function's plain name finds the tests for all of its events:

```sh
mix pluck.tests 'ShopWeb.CartLive.handle_event("add", _, _)'
mix pluck.callers 'ShopWeb.CartLive.handle_event("add", _, _)'
mix pluck.tests "ShopWeb.CartLive.handle_event/3"
```

`mix test --only` takes a label with a string in it, written exactly as `mix pluck.tests` prints it. It can't take one with an atom, because Mix splits what you give it at the first colon. Use the function's plain name there.

### Tests written in a loop

A test inside a `for` becomes one test for each item, and every one of them has to call the function on the label:

```elixir
for {country, price} <- [{"US", 2}, {"FR", 5}, {"the shop", 0}] do
  checks &Shipping.rate/1

  test "sending to #{country} costs #{price}" do
    assert price_to(unquote(country)) == unquote(price)
  end
end

defp price_to("the shop"), do: 0
defp price_to(country), do: Shipping.cost(1, country: country)
```

The label is right for two of these tests and wrong for the third:

```text
1) test sending to the shop costs 0 (Shop.LoopTest)
   test/shop/loop_test.exs:10
   This test is labeled as checking Shop.Shipping.rate/1, and never called it.
```

Write an item like that as a test of its own.

### Tests with no function to name

Some tests check a file, a setting or a database rule, and some start another program that Pluck can't see into. Say why, so that nobody has to look again:

```elixir
unlabeled "reads the config files, and calls no function"

test "no config file holds a password" do
  for file <- Path.wildcard("config/*.exs"), do: refute(File.read!(file) =~ "password")
end
```

`mix pluck.check` accepts a reason in place of a label. A test that has both fails.

## List or run the tests for a function

`mix pluck.tests` lists the tests labeled for a function, or for a whole module, without running them:

```sh
mix pluck.tests "Shop.Cart.total/1"
```

```text
Tests labeled as checking Shop.Cart.total/1: 1
  test/shop/cart_test.exs:7 test an empty cart costs nothing
```

It loads only the test files that have a label with that function's name, so it stays quick in a large umbrella.

To run those tests, use plain `mix test`:

```sh
mix test --only "Shop.Cart.total/1"   # the tests for one function
mix test --only "Shop.Cart"           # the tests for a whole module
```

This lets an agent run the tests for the code it changed instead of the whole suite. Use the module's full name, even where the test uses an alias. Write an Erlang function without its colon, as in `lists.sum/1`.

If no test is labeled for the function, `mix test --only` fails and says what to do next, including from the top of an umbrella, where Mix alone would pass:

```text
No test in this run is labeled as checking Shop.Checkout.receipt/1. That means nobody has looked yet, not that nothing tests it. To list the tests that call it, labeled or not:

    mix pluck.callers "Shop.Checkout.receipt/1"
```

## See where repeats hide

With no function, `mix pluck.tests` shows where your tests are. It doesn't run them:

```sh
mix pluck.tests
```

```text
Tests: 11. They name 6 functions. 1 says why it names none, and 2 have neither.

Functions with the most tests, where repeats hide
  Shop.Cart.total/1: 3 tests in 2 files
  Shop.Checkout.owed/1: 1 test in 1 file
  Shop.Shipping.cost/2: 1 test in 1 file
  Shop.Shipping.rate/1: 1 test in 1 file
  ShopWeb.CartLive.handle_event("add", _, _): 1 test in 1 file
  ShopWeb.CartLive.handle_info({:paid, _}, _): 1 test in 1 file

Labels on a function that only calls another, which may be the one to name
  test/shop/checkout_test.exs:13 test you owe the whole cart: Shop.Checkout.owed/1 only calls Shop.Cart.total/1

All of them, and the tests with no label: _build/test/pluck_tests.txt
```

`Shop.Cart.total/1` has three tests in two files, and two of them check that an empty cart costs nothing. Many tests for one function can also be right, so read them before you remove one.

The screen shows the first 10 of each list. The file has them all, and also lists the tests with a reason and the tests with neither. To look at a part of the project, give it a folder of tests, as in `mix pluck.tests test/shop`.

## Find the tests that call a function

`mix pluck.callers` lists the tests that call a function, whether they are labeled or not. It needs no changes to the tests, so it works on an existing project from the first day.

In the shop above, it finds the checkout test and the invoice test, which never mention `Shop.Cart`:

```sh
mix pluck.callers "Shop.Cart.total/1"
```

```text
3 tests call Shop.Cart.total/1. The map is current.
  test/shop/cart_test.exs:7 test an empty cart costs nothing (labeled)
  test/shop/checkout_test.exs:4 test the receipt says what you paid
  test/shop/invoice_test.exs:3 test the invoice shows the amount
```

A test that calls a function isn't always there to check it. The second test above checks the receipt, not the total. Read the list, and label only the tests that check the function.

The first time, it runs all your tests and saves [a map](#the-saved-map) of what each one calls. After that it answers from the map, and runs only the test files that call the function and are out of date. A test file is out of date when it changed, or when code of your project that its tests ran did, such as the function or a test helper.

A test that never called the function may call it now. So when other test files changed since the map was saved, it doesn't run them, and names them instead:

```text
2 tests call Shop.Cart.total/1.
  test/shop/cart_test.exs:7 test an empty cart costs nothing (labeled)
  test/shop/invoice_test.exs:3 test the invoice shows the amount

1 other test file changed since the map was saved and may call it too: test/shop/checkout_test.exs.

`mix pluck.itall` with the names of those files, or with none for all, brings the map up to date.
```

Arguments after the function go to `mix test`. The map isn't used then: the tests you ask for run each time, so you can narrow the search or include tests that are normally left out:

```sh
mix pluck.callers "Shop.Cart.total/1" test/shop --include slow
```

The map holds functions, and not the values they were called with. The tests also run each time when you ask about [one event](#functions-that-do-many-jobs), about a function that a macro wrote, and about one that isn't your project's own.

A test that `mix test` normally leaves out is in the map once you ran `mix pluck.itall --include slow`, or with the option it needs. When its file is out of date, the answer keeps it and says that not every test ran. A test that failed may be missing, because it may have stopped before the call.

From inside one app of an umbrella, only that app's tests run and are checked. A test file of another app that calls the function is named, and you can ask again from the top.

## Map every function to its tests

`mix pluck.itall` runs your tests and maps every function to the ones that call it, private functions included. Say the shop also has the `Shop.Shipping` module from above, and a `refund/1` that nobody has tested:

```sh
mix pluck.itall
```

```text
Pluck mapped 6 functions and 5 tests.

Functions that no test in this run calls: 1
  lib/shop/checkout.ex:3 Shop.Checkout.refund/1

Tests that run exactly the same functions: 2, in 1 group. They may repeat each other or check different things, so read them before you change one
  2 tests run Shop.Shipping.cost/2, Shop.Shipping.rate/1
    test/shop/shipping_test.exs:9 test the cost grows with the weight
    test/shop/shipping_test.exs:15 test shipping abroad has a higher rate

The whole map, with one function and one test on each line: _build/test/pluck_itall.txt
```

Both lists are places to look, and not verdicts:

- **Functions that no test in this run calls** may need a test, or may be dead code. A function that only runs before the tests, such as an application's `start/2`, is listed too.
- **Tests that run exactly the same functions** are where duplicates hide. The two above share every function, and they are not duplicates: one checks the weight, the other the country. Pluck doesn't compare arguments or assertions, so a person or an agent has to read them.

A large project gets the first few entries of each list. The file has all of them, and the map itself, so an agent can search it for a function or for a test:

```sh
grep "Shop.Cart.total/1" _build/test/pluck_itall.txt
```

```text
  Shop.Cart.total/1  test/shop/cart_test.exs:7 test an empty cart costs nothing (labeled)
  Shop.Cart.total/1  test/shop/checkout_test.exs:4 test the receipt says what you paid
  Shop.Cart.total/1  test/shop/invoice_test.exs:3 test the invoice shows the amount
```

Arguments go to `mix test`, so `mix pluck.itall test/shop` runs only those tests, and prints what is worth a look among them. In an umbrella, name one app's test folder to see that app. A function that no test calls in that run may still be called by another app's tests. A run from the top covers every app and counts those calls too. Tests that are left out of a run, such as excluded ones, are never counted. Functions that a macro wrote, such as a controller's `init/1` or the ones Phoenix makes from template files, are left out. You can still name one in a label.

Some tests load a module again, for example to replace it for a while. The VM forgets its counts for that module, so the map names it, and marks its functions as "maybe called" instead of uncalled. For a full picture, leave those tests out and map the rest.

### The saved map

The map stays between runs, in `_build/test/pluck_map.jsonl`. Your build folder isn't in git, so neither is the map. A run of some test files changes only their part of it, so you can keep it up to date a few files at a time:

```sh
mix pluck.itall test/shop/cart_test.exs
```

It has one line of JSON for each test file, so a tool can read it. This is one line, folded here:

```json
{"file":"test/shop/cart_test.exs","fingerprint":"a91f3c0752d8e6b4","setup_all":["Shop.Cart.open/1"],
 "tests":{"an empty cart costs nothing":["Shop.Cart.total/1"]},"lines":{"an empty cart costs nothing":7},
 "labels":{"an empty cart costs nothing":["Shop.Cart.total/1"]}}
```

- `fingerprint` changes when the test file does, or code that its tests ran. It is empty when only some of the file's tests have run, or when one was left out and what it called is old.
- `tests` has the functions that each test calls, in every app of an umbrella. `setup_all` has those that ran once for the whole file.
- `lines` and `labels` have the line of each test and the functions it names.
- `modules` has the modules that ran without a function of the map, and `lost` those that a test loaded again, so that their calls are not all known. Both are there only when they hold something.

A comment or a moved line in your code doesn't make a test file out of date, since Pluck compares what the compiler made of it. A change to `test_helper.exs`, or to another script in a test folder that isn't a test file, does so for all of the app's test files. A change outside your project's code, such as a setting, a template that isn't compiled, or SQL, doesn't show. Nor does a new version of a dependency.

Plain `mix test` doesn't touch the map. `mix pluck.itall` with no arguments runs everything and updates all of it.

## Refuse new tests with no label

You don't need a new tool for this. Pluck comes with a rule for [Credo](https://github.com/rrrene/credo), so whatever runs Credo for you already, such as your editor, your agent's hooks or CI, also points out a test with no label. A command does the final check.

| | Credo rule | `mix pluck.check` |
| -- | -- | -- |
| When | While the test is written | Before it is merged |
| What it reads | The text of one file, in under a second | Every test, as ExUnit loads it |
| What it misses | A test that a macro writes, and a file nobody ran Credo on | Nothing |

### While a test is written

Point your `.credo.exs` at the rule. It is a file in Pluck's folder, so this works even though Pluck is only a test dependency:

```elixir
%{
  configs: [
    %{
      name: "default",
      requires: ["deps/pluck/credo/label.ex"],
      checks: %{extra: [{Pluck.Credo.Label, []}]}
    }
  ]
}
```

In an umbrella, do this at the top, where the `deps` folder is. If you already have a `.credo.exs`, add the two lines to it.

If Credo stops with `could not load deps/pluck/credo/label.ex`, run `mix deps.get`: Pluck is missing there, or older than 0.4.0. Where Credo has to run without your test dependencies, write `"deps/pluck/credo/*.ex"` instead. Credo then passes without the rule and only mentions `Ignoring an undefined check`, so let `mix pluck.check` catch what it missed.

Now `mix credo` says what to do about a new test, and to look for an existing one first:

```text
[W] ↗ This test names no function. Run `mix pluck.tests "Module.function/arity"`
      to see whether another test checks it already. If none does, put
      `checks &Module.function/arity` above this one, or `unlabeled "why"` when
      there is no function to name.
      test/shop/checkout_test.exs:17:3 #(Shop.CheckoutTest)
```

If your AI agent runs Credo after each edit, you are done: it sees this while it is still working on the test. If it doesn't, most agents can run a command after an edit. In Claude Code, that is a [hook](https://code.claude.com/docs/en/hooks) in `.claude/settings.json`:

```json
{
  "hooks": {
    "PostToolUse": [
      {
        "matcher": "Edit|Write",
        "hooks": [
          { "type": "command", "command": "sh \"${CLAUDE_PROJECT_DIR}/.claude/hooks/credo.sh\"" }
        ]
      }
    ]
  }
}
```

The script in `.claude/hooks/credo.sh` runs Credo on a test file that was edited. Exit code 2 is what shows Claude the answer. It needs `jq`:

```sh
file=$(jq -r .tool_input.file_path)
cd "$CLAUDE_PROJECT_DIR" || exit 0

case "$file" in
  *_test.exs) mix credo --strict "$file" >&2 || exit 2 ;;
esac
```

The rule knows `test`, `property` and `feature`. If you have a macro of your own that defines tests, name it beside them. Otherwise a label above such a test counts for the next one:

```elixir
{Pluck.Credo.Label, tests: [:test, :property, :feature, :page_test]}
```

### Before it is merged

Turn the full check on for every test, and run it in CI beside `mix test`:

```elixir
# config/test.exs
config :pluck, label_every_test: true
```

```sh
mix pluck.check
```

It loads the tests and runs none of them.

Existing tests are exempt once you record them. Do that when you turn the check on, and commit the file it writes. The Credo rule reads the same file, so it leaves those tests alone too:

```sh
mix pluck.check --write-old-tests
```

A tool can make sure that a label is there and that the function runs. It can't tell whether it is the best function to name, so have a reviewer read the labels.

## Keep the tests for a function in one file

Duplicate tests are easier to spot when every test for a function is in the same file. `mix pluck.check` enforces that for the tests you select, using tags you already have:

```elixir
# config/test.exs
config :pluck, one_file_per_function: [topic: :money]
```

The list accepts tags with a value, as above, or without one, as in `[:contract]`. A test is covered when it has any of them. Every covered test must name a function or [say why it names none](#tests-with-no-function-to-name), and within each app the covered tests that name the same function must be in one file.

Existing tests are exempt here too. Record them once, when you turn the check on, and commit the file it writes:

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

The file it names is the one that has an old test for the function. If there is none, it is the file that had a test for it first, according to `git blame`, and if git can't tell, the file with the most of them.

CI services and cloud agents often work in a shallow clone, which has only part of the history. When that is too little to tell which file was first, the check stops and says so. In CI, fetch the full history:

```yaml
- uses: actions/checkout@v7
  with:
    fetch-depth: 0
- run: mix pluck.check
```

In a clone you already have, run `git fetch --unshallow`.

A function with a default argument counts as one function here. A test labeled `cost/2` belongs in the same file as the tests labeled `cost/1`. A label that names an event counts as a function of its own, so the tests for each event of a large page can have their own file.

A test is identified by its module and name. An old test that is renamed or moved to another module counts as new. Moving a whole module to another file changes nothing.

## Limits

A label proves that a test calls the function. It doesn't prove that the test checks the right thing.

Pluck doesn't see:

- Anything outside the Erlang VM, such as a database function or another program that the test starts. A test of the database itself, such as a constraint, a trigger or a migration, often has no function to name.
- A call from a server that was running before the test, unless the server says who it is working for. `Task` and LiveView do, also when a server that your test started asks for the task. For a cache that starts with your app, label the public function that the test calls, and not the private one that runs inside the server. When a label fails and the function did run in such a server, the failure says so.
- A call made in `setup_all`, when it checks a label, since that runs before any test. The map does have it, for the whole test file. A `setup` counts, also one in a case your tests share.
- What a database connection does as it opens, such as the function you give Postgrex as `after_connect`. Its library starts connections from a process that began with your app, also when a test starts the pool.
- A call that the compiler inlined.
- Which test a call was for, when a server works for several tests in turn and says so each time. `mix pluck.itall` and `mix pluck.callers` list the function under each of those tests. A label can only be fooled by that when the tests run at the same time and call the function very often.

Labels are cheap, so you can label every test: 2,000 tiny tests take 0.2 seconds with labels, and about the same without. The VM follows a labeled function until the end of the run, which adds about 0.2 microseconds to each call. When tests call one faster than Pluck can note each call, the VM counts the calls instead. That keeps a function called millions of times cheap, though a burst from many tests at once can still take up to about 1 GB of memory for a moment.

`mix pluck.tests` finds a label by the function's name in the text of a test file. If a macro of yours writes some labels for a function, and others are written out, it lists only the ones written out.

## Contributing

Bug reports and ideas are welcome in the [issues](https://github.com/kyroco/pluck/issues). The [contributing guide](https://github.com/kyroco/pluck/blob/main/CONTRIBUTING.md) covers running the tests and sending a pull request.

## License

Apache License 2.0. See [LICENSE](LICENSE).
