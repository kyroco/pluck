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
  # A line whose fingerprint is empty holds only a part of what its file calls, or some that is old.

  alias Pluck.Fingerprint

  # What makes a run leave out some of a file's tests, and what makes it leave out whole files.
  @narrow ~r/^(--only|--exclude|--name-pattern|-n)(=|$)|:\d+$/
  @fewer ~r/^--(failed|stale|partitions)(=|$)/

  def path, do: Path.join(Mix.Project.build_path(), "pluck_map.jsonl")

  # The lines by file, without those of test files that are gone.
  def read(now) do
    text =
      case File.read(path()) do
        {:ok, text} -> text
        _ -> ""
      end

    for json <- String.split(text, "\n", trim: true),
        {:ok, %{"file" => file, "fingerprint" => _, "setup_all" => _, "tests" => _} = line} <-
          [JSON.decode(json)],
        File.exists?(Path.expand(file, now.root)),
        into: %{},
        do: {file, line}
  end

  # From inside one app of an umbrella, only that app's tests can be run and checked.
  def here?(file, now), do: Path.type(shown(file, now)) == :relative
  def tests_here(now), do: for({file, _} <- now.tests, here?(file, now), do: file)

  # Runs these test files. From the top of an umbrella, mix finds only those in `apps/`.
  def run_files(files, now) do
    {strange, usual} =
      Enum.split_with(files, fn file ->
        Mix.Project.umbrella?() and not String.starts_with?(file, "apps/")
      end)

    apart =
      for {_, path} <- now.apps,
          mine = Enum.filter(strange, &Fingerprint.inside?(&1, path)),
          mine != [] do
        cd = Path.expand(path, now.root)
        run(Enum.map(mine, &Path.relative_to(&1, path)), now, cd)
      end

    together = if usual != [], do: [run(Enum.map(usual, &shown(&1, now)), now)], else: []
    Enum.find_value(together ++ apart, 0, fn {status, _} -> if status != 0, do: status end)
  end

  # Runs tests, and puts what they call in the map. `now` is the project from before the run.
  def run(args, now, cd \\ File.cwd!()) do
    printed = args ++ ["--formatter", "ExUnit.CLIFormatter"]
    given = {:apps, Map.keys(now.apps)}
    {status, found} = Pluck.Run.collect(Pluck.Callers, printed, given, cd: cd)
    if "--dry-run" not in args, do: save(found, Enum.map(args, &from_root(&1, cd, now)), now)
    {status, found}
  end

  defp save(found, args, now) do
    saved = read(now)
    narrow? = Enum.any?(args, &(&1 =~ @narrow))
    lost = found |> Pluck.Run.lost() |> Enum.map(&Pluck.name/1) |> Enum.sort()

    ran =
      for {:file, _app, file, one} <- found,
          into: %{},
          do: {Path.relative_to(file, now.root), {one, narrow? or one.partial}}

    # A file with no test in it is in the map too, or it would look forgotten.
    nothing = %{tests: [], left: [], setup_all: [], modules: []}
    ran = Map.merge(Map.new(asked(found, args, now), &{&1, {nothing, false}}), ran)

    old = Map.take(saved, Map.keys(ran))
    then = old |> Map.values() |> Fingerprint.of(now)

    lines =
      for {file, {one, part?}} <- ran, do: merged(file, one, lost, part?, old[file], then[file])

    fresh = Fingerprint.of(for({line, true} <- lines, do: line), now)
    prints = for {%{"file" => file} = line, _} <- lines, do: {file, line, fresh[file] || ""}

    lines =
      Map.new(prints, fn {file, line, print} -> {file, Map.put(line, "fingerprint", print)} end)

    write(Map.merge(saved, lines))
  end

  # The new line of a file with what stays of the old one, and whether that is all it calls now.
  defp merged(file, one, lost, part?, nil, _then),
    do: {file |> line(one, lost, []) |> Map.delete("left"), not part?}

  # When the file did not change, what a part of its tests called adds to all that was known of it.
  defp merged(file, one, lost, true, %{"fingerprint" => then} = old, then) do
    known = Map.keys(old["tests"])
    {file |> line(one, lost, known) |> Map.delete("left") |> keep(old, known), true}
  end

  defp merged(file, one, lost, part?, old, then) do
    {left, line} = file |> line(one, lost, []) |> Map.pop!("left")
    left = Enum.filter(left, &is_map_key(old["tests"], &1))
    line = if left == [], do: line, else: keep(line, old, left)
    {line, old["fingerprint"] == then or (left == [] and not part?)}
  end

  # The test files that this run loaded, unless it left some out: those that were named, or all.
  # What is no path is the value of an option. A folder may be one too, so it stands for no file.
  defp asked(found, args, now) do
    some? = Enum.any?(args, &(&1 =~ @fewer or &1 =~ @narrow))
    apps = for {:finished, app, false} <- found, not some?, do: now.apps[app]

    # Mix takes a path from the top, and also one as it is inside an app.
    given =
      for arg <- args,
          path <- [arg | Enum.map(apps, &Path.join(&1, arg))],
          File.exists?(Path.expand(path, now.root)),
          do: path

    for {file, _} <- now.tests,
        Enum.any?(apps, &Fingerprint.inside?(file, &1)),
        given == [] or file in given,
        do: file
  end

  defp from_root("-" <> _ = option, _cd, _now), do: option
  defp from_root(file, cd, now), do: file |> Path.expand(cd) |> Path.relative_to(now.root)

  # `known` are the names that the file's tests have in the map already.
  defp line(file, one, lost, known) do
    # Two modules of a file can have a test of the same name, also when only one of them started.
    ids = for({test, _} <- one.tests, uniq: true, do: {test.module, test.name}) ++ one.left
    twice = Enum.frequencies_by(ids, &elem(&1, 1))

    called = fn {module, name} ->
      whole = "#{Pluck.name(module)} #{short(name)}"
      if twice[name] > 1 or whole in known, do: whole, else: short(name)
    end

    tests = for {test, calls} <- one.tests, do: {called.({test.module, test.name}), test, calls}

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
      "lost" => lost,
      "left" => Enum.map(one.left, called)
    }
  end

  defp names(functions), do: functions |> Enum.map(&Pluck.name/1) |> Enum.uniq() |> Enum.sort()

  # Adds what these tests of the old line called, unless they ran again.
  defp keep(line, old, left) do
    line =
      Enum.reduce(~w(tests lines labels), line, fn key, line ->
        Map.update!(line, key, &Map.merge(Map.take(old[key] || %{}, left), &1))
      end)

    Enum.reduce(~w(setup_all modules lost), line, fn key, line ->
      Map.update!(line, key, &Enum.sort(Enum.uniq(&1 ++ (old[key] || []))))
    end)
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
