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

      {file, definitions, _passes} ->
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
    with {_file, definitions, _passes} <- definitions(module),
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

  # The function that this one only calls, such as validate/1 for `def cast(value), do: validate(value)`.
  # It has one clause with plain arguments, and nothing in it but that call.
  def passes_to(label) do
    {module, name, arity} = label |> Pluck.mfa() |> full()
    with {_file, _definitions, passes} <- definitions(module), do: passes[{name, arity}]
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
      names = for {fun, _, _, _} <- definitions, into: MapSet.new(), do: fun

      passes =
        for {{name, arity}, _, _, [{_, args, [], body}]} <- definitions,
            Enum.all?(args, &variable?/1),
            {_, _, _} = to <- [only_call(body, module, names)],
            to != {module, name, arity},
            into: %{},
            do: {{name, arity}, to}

      found =
        for {fun, _, meta, _} <- Enum.sort(definitions), do: {fun, meta[:context], meta[:line]}

      {file, found, passes}
    else
      _ -> nil
    end
  end

  defp only_call({{:., _, [to, name]}, _, args}, _module, _names)
       when is_atom(to) and is_atom(name),
       do: if(Enum.all?(args, &plain?/1), do: {to, name, length(args)})

  defp only_call({name, _, args}, module, names) when is_atom(name) and is_list(args) do
    if MapSet.member?(names, {name, length(args)}) and Enum.all?(args, &plain?/1),
      do: {module, name, length(args)}
  end

  defp only_call(_body, _module, _names), do: nil

  defp variable?({name, _, context}), do: is_atom(name) and is_atom(context)
  defp variable?(_), do: false

  # A variable, a field, or a collection of those. A value written out is a decision, such as the
  # address that a request goes to.
  defp plain?({:{}, _, values}), do: Enum.all?(values, &plain?/1)
  defp plain?({:%{}, _, pairs}), do: Enum.all?(pairs, &plain?/1)
  defp plain?({{:., _, [from, field]}, _, []}) when is_atom(field), do: variable?(from)
  defp plain?({one, two}), do: plain?(one) and plain?(two)
  defp plain?({_, _, _} = other), do: variable?(other)
  defp plain?(list) when is_list(list), do: Enum.all?(list, &plain?/1)
  defp plain?(_value), do: false
end
