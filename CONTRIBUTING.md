# Contributing to Pluck

Bug reports, ideas and pull requests are welcome, whether you write the code yourself or with an AI agent.

## Report a problem

Open an issue with what you did, what you expected and what happened. A small test that reproduces it helps most, along with your Pluck version and the output of `elixir --version`.

If Pluck says a test never called a function and you know it did, check the [limits](README.md#limits) first. If your case isn't listed there, it's a bug.

Report security problems in private, as the [security policy](SECURITY.md) describes.

## Propose a change

Small fixes can go straight to a pull request. For a new feature or a change in behavior, open an issue first, so we agree on the problem before you write the code.

Pluck stays small on purpose. It only holds rules that any Elixir project can use. A rule that belongs to one company or one framework should be its own package.

## Run the tests

You need Elixir 1.20 or later, and git.

```sh
git clone https://github.com/kyroco/pluck.git
cd pluck
mix deps.get
mix test
```

Each test generates a throwaway umbrella with two apps and runs `mix` inside it, because what Pluck promises, such as a wrong label failing `mix test`, can only be proven by a real run. The generator is `test/support/made_project.ex`.

This is also why Pluck's own tests carry no labels: the code they check runs in that second `mix`, where a label can't see the call.

## Send a pull request

1. Look for an existing test before you add one. Pluck exists to stop duplicate tests, and that applies here too.
2. For a bug fix or a new feature, include a test that fails without your change.
3. If the behavior changes, update `README.md` and `CHANGELOG.md`.
4. Run what CI runs:

   ```sh
   mix format --check-formatted
   MIX_ENV=test mix compile --warnings-as-errors
   mix test
   ```

5. Say what the change does and why. You are responsible for code an agent wrote for you, so read it before you send it.

Contributions are released under the Apache License 2.0, and everyone taking part follows the [code of conduct](CODE_OF_CONDUCT.md).
