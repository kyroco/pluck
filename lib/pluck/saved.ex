defmodule Pluck.Saved do
  @moduledoc false
  # The map that stays between runs: one file in the build folder, with one line of JSON for each
  # test file. The Rust version of Pluck writes the same format.
  #
  #     {"file":"test/paid_test.exs","fingerprint":"a91f3c0752d8e6b4","setup_all":["Bank.open/1"],
  #      "tests":{"takes off":["Bank.take/2","Shop.paid/2"]}}
  #
  # Beside those, `lines` has the line of each test, `labels` the functions it names, `modules` the
  # modules that ran without a function of the map, and `lost` those that a test loaded again.
  # A line whose fingerprint is empty holds only a part of what its file calls.

  alias Pluck.Fingerprint

  @narrow ~r/^(--only|--exclude|--name-pattern|-n)(=|$)|:\d+$/

  def path, do: Path.join(Mix.Project.build_path(), "pluck_map.jsonl")

  # The lines by file, without those of test files that are gone.
  def read(now) do
    with {:ok, text} <- File.read(path()) do
      for json <- String.split(text, "\n", trim: true),
          {:ok, %{"file" => file, "fingerprint" => _, "setup_all" => _, "tests" => _} = line} <-
            [JSON.decode(json)],
          File.exists?(Path.expand(file, now.root)),
          into: %{},
          do: {file, line}
    else
      _ -> %{}
    end
  end

  # From inside one app of an umbrella, the lines of that app's tests.
  def here(now), do: Map.filter(read(now), fn {file, _} -> here?(file, now) end)
  def tests_here(now), do: for({file, _} <- now.tests, here?(file, now), do: file)
  defp here?(file, now), do: Path.type(shown(file, now)) == :relative

  # Runs tests, and puts what they call in the map. `now` is the project from before the run.
  def run(args, now) do
    {status, found} = Pluck.Run.collect(Pluck.Callers, args, {:apps, Map.keys(now.apps)})
    if "--dry-run" not in args, do: save(found, args, now)
    {status, found}
  end

  defp save(found, args, now) do
    saved = read(now)
    narrow? = Enum.any?(args, &(&1 =~ @narrow))
    lost = found |> Pluck.Run.lost() |> Enum.map(&Pluck.name/1) |> Enum.sort()

    ran =
      for {:file, _app, file, one} <- found, into: %{} do
        file = Path.relative_to(file, now.root)
        {file, {line(file, one, lost), narrow? or one.partial}}
      end

    # A file with no test in it is in the map too, or it would look forgotten.
    nothing = %{tests: [], setup_all: [], modules: []}
    ran = Map.merge(Map.new(asked(found, args, now), &{&1, {line(&1, nothing, []), false}}), ran)

    then = saved |> Map.take(Map.keys(ran)) |> Map.values() |> Fingerprint.of(now)

    lines =
      for {file, {line, part?}} <- ran do
        old = saved[file]
        current? = old != nil and old["fingerprint"] == then[file]
        line = if old && (part? or current?), do: keep(line, old), else: line
        {line, current? or not part?}
      end

    fresh = Fingerprint.of(for({line, true} <- lines, do: line), now)

    lines =
      for {%{"file" => file} = line, _} <- lines,
          into: %{},
          do: {file, Map.put(line, "fingerprint", fresh[file] || "")}

    write(Map.merge(saved, lines))
  end

  # The test files that this run loaded, when it was asked for whole files.
  defp asked(found, args, now) do
    apps = for {:finished, app} <- found, do: now.apps[app]

    files =
      for file <- Map.keys(now.tests), Enum.any?(apps, &Fingerprint.inside?(file, &1)), do: file

    case Enum.reject(args, &String.starts_with?(&1, "-")) do
      [] -> files
      given -> Enum.filter(files, &(&1 in Enum.map(given, fn one -> from_root(one, now) end)))
    end
  end

  defp from_root(file, now), do: file |> Path.expand() |> Path.relative_to(now.root)

  defp line(file, one, lost) do
    # Two modules of a file can have a test of the same name.
    twice = one.tests |> Enum.frequencies_by(fn {test, _} -> test.name end)

    tests =
      for {test, functions} <- one.tests do
        name = short(test.name)
        name = if twice[test.name] > 1, do: "#{Pluck.name(test.module)} #{name}", else: name
        {name, test, functions}
      end

    listed = Enum.concat([one.setup_all | Enum.map(one.tests, &elem(&1, 1))])
    other = one.modules -- Enum.map(listed, &elem(&1, 0))

    %{
      "file" => file,
      "setup_all" => names(one.setup_all),
      "tests" => for({name, _, functions} <- tests, into: %{}, do: {name, names(functions)}),
      "lines" =>
        for(
          {name, test, _} <- tests,
          # A macro in another file may have written the test.
          String.ends_with?(test.file, file),
          into: %{},
          do: {name, test.line}
        ),
      "labels" =>
        for(
          {name, %{functions: [_ | _] = functions}, _} <- tests,
          into: %{},
          do: {name, names(Enum.map(functions, &Pluck.mfa/1))}
        ),
      "modules" => names(other),
      "lost" => lost
    }
  end

  defp names(functions), do: functions |> Enum.map(&Pluck.name/1) |> Enum.uniq() |> Enum.sort()

  # What the tests called that did not run this time.
  defp keep(line, old) do
    left = Map.keys(old["tests"]) -- Map.keys(line["tests"])

    if left == [] do
      line
    else
      line =
        Enum.reduce(~w(tests lines labels), line, fn key, line ->
          Map.update!(line, key, &Map.merge(Map.take(old[key] || %{}, left), &1))
        end)

      Enum.reduce(~w(setup_all modules lost), line, fn key, line ->
        Map.update!(line, key, &Enum.sort(Enum.uniq(&1 ++ (old[key] || []))))
      end)
    end
  end

  # Another run may read the map meanwhile, so it changes in one step.
  defp write(lines) do
    text = for {_, line} <- Enum.sort(lines), do: [json(line), "\n"]
    File.mkdir_p!(Path.dirname(path()))
    new = "#{path()}.#{System.pid()}"
    File.write!(new, text)
    File.rename!(new, path())
  end

  defp json(line) do
    for key <- ~w(file fingerprint setup_all tests lines labels modules lost),
        value = line[key],
        key in ~w(file fingerprint setup_all tests) or value not in [[], %{}] do
      {key, value}
    end
    |> :json.encode_key_value_list(&encode/2)
  end

  defp encode(%{} = pairs, encoder),
    do: pairs |> Enum.sort() |> :json.encode_key_value_list(encoder)

  defp encode(value, encoder), do: JSON.protocol_encode(value, encoder)

  # ExUnit puts the kind before the name, and only "test" goes without saying.
  @kinds ["test ", "property ", "feature ", "doctest "]

  defp short(name) do
    name = Atom.to_string(name)
    rest = String.replace_prefix(name, "test ", "")
    if String.starts_with?(rest, @kinds), do: name, else: rest
  end

  # A test as the commands print it.
  def where(line, name, now) do
    at = if number = line["lines"][name], do: ":#{number}"
    kind = if String.starts_with?(name, @kinds), do: "", else: "test "
    "#{shown(line["file"], now)}#{at} #{kind}#{name}"
  end

  # A path from the project's top as it is from here.
  def shown(file, now), do: file |> Path.expand(now.root) |> Path.relative_to_cwd()

  def labeled?(line, name, function), do: function in (line["labels"][name] || [])
end
