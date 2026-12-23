defmodule Pluck.Functions do
  @moduledoc false
  # What the compiler recorded about a module's functions: the ones its author wrote, private ones
  # included, and the arities that a default argument adds.

  @doc false
  # Leaves out what a macro wrote, such as a controller's `init/1`, and the extra arities of a
  # default argument, which only call the full one.
  def written(module) do
    case definitions(module) do
      nil ->
        for {name, arity} <- module.module_info(:functions),
            name != :module_info,
            by_hand?(name),
            do: {{module, name, arity}, nil, nil}

      {file, definitions} ->
        for {{name, arity}, nil, line} <- definitions,
            by_hand?(name),
            do: {{module, name, arity}, file, line}
    end
  end

  @doc false
  # `total(prices, opts \\ [])` is total/1 and total/2 to the compiler, and one function to its
  # author, so total/1 gives total/2.
  def full({_module, _name, args} = label) when is_list(args), do: label

  def full({module, name, arity} = mfa) do
    with {_file, definitions} <- definitions(module),
         {_, :elixir_def, line} <- List.keyfind(definitions, {name, arity}, 0),
         [full | _] <-
           for(
             {{^name, more}, by, ^line} <- definitions,
             more > arity,
             by != :elixir_def,
             do: more
           ) do
      {module, name, full}
    else
      _ -> mfa
    end
  end

  def exists?({module, name, arity}) when is_integer(arity),
    do: Code.ensure_loaded?(module) and {name, arity} in module.module_info(:functions)

  def exists?({_, _, _} = label), do: label |> Pluck.mfa() |> exists?()
  def exists?(module), do: Code.ensure_loaded?(module)

  defp by_hand?(name) do
    name = Atom.to_string(name)
    not String.starts_with?(name, ["__", "-"]) and not String.contains?(name, " (overridable ")
  end

  # The file, and each function with what wrote it (nil for the author) and its line. Read once for
  # each module, since a run asks about the same few again and again.
  defp definitions(module) do
    key = {__MODULE__, module}
    with nil <- Process.get(key), do: tap({:read, read(module)}, &Process.put(key, &1))
    {:read, found} = Process.get(key)
    found
  end

  defp read(module) do
    with [_ | _] = beam <- :code.which(module),
         {:ok, {_, debug_info: {:debug_info_v1, backend, data}}} <-
           :beam_lib.chunks(beam, [:debug_info]),
         {:ok, %{file: file, definitions: definitions}} <-
           backend.debug_info(:elixir_v1, module, data, []) do
      {file,
       for({fun, _, meta, _} <- Enum.sort(definitions), do: {fun, meta[:context], meta[:line]})}
    else
      _ -> nil
    end
  end
end
