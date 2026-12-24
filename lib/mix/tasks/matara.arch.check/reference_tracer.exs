defmodule Matara.Arch.ReferenceTracer do
  @moduledoc false

  @calls [:remote_function, :remote_macro, :imported_function, :imported_macro]

  def start do
    :ets.new(__MODULE__, [:named_table, :public, :set])
    :ets.new(__MODULE__.Calls, [:named_table, :public, :set])
    :ets.new(__MODULE__.Impls, [:named_table, :public, :set])
  end

  def references do
    for {caller, callee, file, line} <- recorded(__MODULE__),
        caller != callee,
        do: {caller, callee, file, line}
  end

  def calls do
    for {caller, {module, _name, _arity} = call, file, line} <- recorded(__MODULE__.Calls),
        caller != module,
        do: {caller, call, file, line}
  end

  def trace({:on_module, _bytecode, _}, env) do
    if impl = Module.get_attribute(env.module, :__impl__) do
      :ets.insert(__MODULE__.Impls, {env.module, Keyword.fetch!(impl, :for)})
    end

    :ok
  end

  def trace({:remote_function, meta, module, :behaviour_info, 1}, env),
    do: record(module, meta, env)

  def trace({kind, meta, module, name, arity}, env) when kind in @calls do
    record(module, meta, env)
    record(__MODULE__.Calls, {module, name, arity}, meta, env)
  end

  def trace({:struct_expansion, meta, module, _keys}, env), do: record(module, meta, env)

  def trace({:alias_reference, meta, module}, env), do: record(module, meta, env)

  def trace(_event, _env), do: :ok

  defp record(module, meta, env), do: record(__MODULE__, module, meta, env)

  defp record(_table, _callee, _meta, %{module: nil}), do: :ok

  defp record(table, callee, meta, env) do
    file = Path.relative_to_cwd(env.file)

    if String.starts_with?(file, "lib/") do
      :ets.insert(table, {{env.module, callee, file, meta[:line] || env.line}})
    end

    :ok
  end

  defp recorded(table) do
    impls = Map.new(:ets.tab2list(__MODULE__.Impls))

    for {{caller, callee, file, line}} <- :ets.tab2list(table),
        do: {Map.get(impls, caller, caller), callee, file, line}
  end
end
