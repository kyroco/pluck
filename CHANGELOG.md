# Changelog

## 0.1.1

- `mix pluck.check` treats a function with a default argument as one function. Tests labeled `total/1` and `total/2` in two files used to pass.
- When a label has the wrong arity, the failure says which arity the test called.
- `mix test --only AWS` no longer fails when a test has its own `@tag :AWS`.
- The README has a table of contents, and examples for private functions, default arguments and dry runs.

## 0.1.0

The first version. A test names the function it checks, and fails if it never calls it. You can run the tests for one function or module, list every test that calls a function, and keep a function's tests in one file.
