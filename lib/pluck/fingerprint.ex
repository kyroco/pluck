defmodule Pluck.Fingerprint do
  @moduledoc false
  # One short value for a test file, which changes when the file does, or the project's code that
  # its tests ran. The first half stands for the file and the second for the code.
  #
  # Code is compared as the compiler made it, so a comment or a moved line changes nothing. A test
  # file and the scripts beside it, such as test_helper.exs, are compared as they are written.

  defstruct [:root, :apps, :tests, :helpers, :beams]

  # The project as it is now, compiled. Taken before a run, it gives what changes meanwhile a fingerprint
  # that will not match.
  def now do
    Mix.Task.run("compile")
    root = root()
    apps = Map.new(apps(), fn {app, path} -> {app, Path.relative_to(Path.expand(path), root)} end)
    beams = for {app, _} <- apps, beam <- beams(app), into: %{}, do: beam

    found = for {app, path} <- apps, do: test_files(app, Path.expand(path, root))
    [tests, scripts] = for at <- [0, 1], do: Enum.flat_map(found, &elem(&1, at))

    [tests, scripts] =
      for files <- [tests, scripts], do: Enum.map(files, &Path.relative_to(&1, root))

    helpers =
      Map.new(apps, fn {_, path} ->
        {path, for(file <- scripts, inside?(file, path), do: [file, read(root, file)]) |> short()}
      end)

    tests = at_once(tests, &{&1, text(&1, root)})
    %__MODULE__{root: root, apps: apps, tests: tests, helpers: helpers, beams: beams}
  end

  # The files that `mix test` loads in an app when none is named, and the scripts beside them.
  defp test_files(app, path) do
    config =
      if app == Mix.Project.config()[:app],
        do: Mix.Project.config(),
        else: Mix.Project.in_project(app, path, fn _ -> Mix.Project.config() end)

    wild = fn pattern ->
      for folder <- config[:test_paths] || ["test"],
          file <- [
            Path.join(path, folder) | Path.wildcard(Path.join([path, folder, "**", pattern]))
          ],
          File.regular?(file),
          uniq: true,
          do: file
    end

    filters = config[:test_load_filters] || [&String.ends_with?(&1, "_test.exs")]
    load? = fn file -> Enum.any?(filters, &fits?(&1, Path.relative_to(file, path))) end
    tests = (config[:test_pattern] || "*.{ex,exs}") |> wild.() |> Enum.filter(load?)
    {tests, wild.("*.exs") -- tests}
  end

  defp fits?(%Regex{} = filter, file), do: Regex.match?(filter, file)
  defp fits?(filter, file) when is_binary(filter), do: filter == file
  defp fits?(filter, file), do: filter.(file)

  # Whether the map would have the function if a test called it. It has what the project's authors
  # wrote, with every default argument.
  def maps?({module, _, _} = mfa, now) do
    ours?(module, now) and mfa in Enum.map(Pluck.Functions.written(module), &elem(&1, 0))
  end

  def gone?({module, _, _} = mfa, now),
    do: ours?(module, now) and not Pluck.Functions.exists?(mfa)

  defp ours?(module, now) do
    for {app, _} <- now.apps, do: Code.append_path(ebin(app))
    is_map_key(now.beams, Pluck.name(module)) and Code.ensure_loaded?(module)
  end

  # The project's apps and where they are. From inside one app of an umbrella, that is the app and
  # those it depends on.
  def apps do
    config = Mix.Project.config()

    Mix.Project.apps_paths() ||
      for {app, path} <- Mix.Project.deps_paths(),
          Path.relative_to(path, root()) != path,
          Path.relative_to(path, Mix.Project.deps_path()) == path,
          into: %{config[:app] => "."},
          do: {app, path}
  end

  # An app of an umbrella shares the lock file at its top.
  defp root, do: Mix.Project.config()[:lockfile] |> Path.expand() |> Path.dirname()

  defp ebin(app), do: Path.join([Mix.Project.build_path(), "lib", "#{app}", "ebin"])

  defp beams(app) do
    for path <- Path.wildcard(Path.join(ebin(app), "*.beam")) do
      name = path |> Path.basename(".beam") |> String.to_atom() |> Pluck.name()
      {name, {path, stat(path)}}
    end
  end

  defp stat(path) do
    with {:ok, %{mtime: mtime, size: size}} <- File.stat(path), do: {mtime, size}
  end

  # The fingerprint of each line of the map.
  def of(lines, now) do
    lines =
      for line <- lines,
          do: {line["file"], now.tests[line["file"]] || text(line["file"], now.root), ran(line)}

    code =
      lines
      |> Enum.flat_map(fn {_, {_, named}, ran} -> named ++ ran end)
      |> Enum.uniq()
      |> Enum.flat_map(&if beam = now.beams[&1], do: [{&1, beam}], else: [])
      |> at_once(fn {module, beam} -> {module, code(beam)} end)

    Map.new(lines, fn {file, {own, named}, ran} ->
      helpers = for {path, short} <- Enum.sort(now.helpers), inside?(file, path), do: short
      ran = for module <- Enum.sort(Enum.uniq(named ++ ran)), do: [module, code[module] || []]
      {file, own <> short([helpers, ran])}
    end)
  end

  def same_file?(one, other), do: String.slice(one, 0, 8) == String.slice(other, 0, 8)

  # The modules of the functions a line holds, and the others it ran, or may have run.
  defp ran(line) do
    functions = Enum.concat([line["setup_all"] | Map.values(line["tests"])])

    for(function <- functions, uniq: true, do: module(function)) ++
      (line["modules"] || []) ++ (line["lost"] || [])
  end

  defp module(function) do
    {dot, 1} = function |> :binary.matches(".") |> List.last()
    binary_part(function, 0, dot)
  end

  # A test file, and the modules it names. One it only uses while it is compiled, such as
  # a shared case or a struct, can change the test too.
  defp text(file, root) do
    text = read(root, file)
    named = for [name] <- Regex.scan(~r/\b[A-Z]\w*(?:\.[A-Z]\w*)*/, text), uniq: true, do: name
    {short(text), named}
  end

  defp read(root, file) do
    case File.read(Path.expand(file, root)) do
      {:ok, text} -> text
      _ -> ""
    end
  end

  defp code({path, before}) do
    with true <- stat(path) == before,
         {:ok, {_, md5}} <- :beam_lib.md5(String.to_charlist(path)),
         do: md5,
         else: (_ -> "changed while the tests ran")
  end

  def inside?(_file, "."), do: true
  def inside?(file, path), do: String.starts_with?(file, path <> "/")

  defp short(text),
    do: text |> :erlang.md5() |> binary_part(0, 4) |> Base.encode16(case: :lower)

  # Each item is copied to a process of its own, and so is what `fun` holds, which should be little.
  defp at_once(list, fun) do
    list
    |> Task.async_stream(fun, ordered: false, timeout: :infinity)
    |> Map.new(fn {:ok, pair} -> pair end)
  end
end
