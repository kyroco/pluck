# Changelog

Releases are named after instruments you pluck, in alphabetical order.

## 0.6.1 "Guzheng"

- `mix pluck.check` stops when a clone has too little git history to tell which file a function's tests belong in, and says how to fetch the rest. It used to name a file anyway, and it could be the wrong one.

## 0.6.0 "Fandyr"

- New: a saved map of what each test calls, in `_build/test/pluck_map.jsonl`, with one line of JSON for each test file. It stays between runs.
- `mix pluck.callers` answers from the map. It runs only the test files that call the function and changed since, or whose code did, and it names other test files that may call the function by now. With no map yet it runs all the tests, as before, and saves one.
- `mix pluck.itall` with some of the tests changes only their part of the map. It used to replace the whole map.
- The map keeps the calls into every app of an umbrella, also when that app's own tests did not run.
- A call made in `setup_all` is tied to the test file that made it.

## 0.5.0 "Ektara"

- Every `setup` counts, wherever `use Pluck` stands. A `setup` above it, such as one in a case that tests share, ran before Pluck watched, and the label failed with "never called it".
- The Credo rule knows `property` and `feature` too. It didn't see them, so a label above one counted for the next test, and a test with no label could pass.
- The README says what Credo does where Pluck is missing or too old.

## 0.4.0 "Dulcimer"

- New: a rule for Credo, `Pluck.Credo.Label`, points out a test with neither a label nor a reason while it is written. Your editor, your agent's hooks or CI may run Credo already, and then nothing else is needed.
- New: `config :pluck, label_every_test: true` makes `mix pluck.check` cover every test, whatever its tags.
- The README says how to have new tests labeled with the tools you already run.
- A label counts the work of a task that a server asked for, when the test started that server. The label failed with "never called it", while `mix pluck.itall` listed the test.
- Calls made in a test's `on_exit` count, for labels and for the map.
- A test file with a helper of its own named `checks` or `unlabeled` gets an error that says so.
- The README says how to count the calls made in the `setup` of a shared case.

## 0.3.0 "Charango"

- New: `unlabeled "reason"` says why a test names no function. `mix pluck.check` accepts it in place of a label. Add `unlabeled: 1` to `locals_without_parens` in your `.formatter.exs`.
- New: `mix pluck.tests` with no function shows the functions with the most tests, which is where repeats hide, and lists the tests with no label.
- New: it also lists the labels on a function that only calls another one, which may be the one to name.
- When a label fails and the function did run, but in a process that works for no test, the failure says so.
- A second `use Pluck` in the same test module, or in a case it shares, no longer makes good tests fail.
- `mix pluck.itall` and `mix pluck.callers` no longer run out of memory when tests call a function millions of times. The Erlang VM now counts the calls, where each one used to send a message. A small example went from 805 MB to 71.
- A label on a function like that no longer fills the memory either. The same example went from 1.1 GB to 115 MB, and from 1.5 seconds to 0.2.
- `mix pluck.itall` says which modules a test loaded again. It used to miss every later call to them, and say nothing.
- A label no longer fails a good test that calls the function only after loading its module again.
- The README says how to choose the function to name, how labels work on default arguments and on tests written in a loop, what to label when a server does the work, and that every app in an umbrella needs the formatter setting.

## 0.2.0 "Banjo"

- A label can name one job of a function that does many, such as `checks CartLive.handle_event("add", _, _)` or `checks CartLive.handle_info({:paid, _}, _)`. Every command takes the same form.
- `mix pluck.itall` maps every function in the project to the tests that call it. It shows the functions that no test calls, and the tests that run exactly the same functions.
- `mix pluck.tests "Shop.Cart.total/1"` lists the tests labeled for a function or a module without running them. It loads only the test files that name the function.
- A call from a short process that a supervisor started, such as a page that closes at once, now always counts. Pluck used to ask the process who it worked for, and could be too late.
- Labels no longer slow a large suite down. Each one used to add about 10 milliseconds, and labeled tests waited for each other. 2,000 tiny labeled tests went from 20.7 seconds to 0.1.
- `mix pluck.check` treats a function with a default argument as one function. Tests labeled `total/1` and `total/2` in two files used to pass.
- When a label has the wrong arity, the failure says which arity the test called.
- `mix test --only AWS` no longer fails when a test has its own `@tag :AWS`.
- The README has a table of contents, and examples for private functions, default arguments, event labels and the new commands.

## 0.1.0 "Autoharp"

The first version. A test names the function it checks, and fails if it never calls it. You can run the tests for one function or module, list every test that calls a function, and keep a function's tests in one file.
