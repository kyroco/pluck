# Changelog

Releases are named after instruments you pluck, in alphabetical order.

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
