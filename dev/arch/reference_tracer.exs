defmodule Matara.Arch.ReferenceTracer do
  @moduledoc false

  @calls [:remote_function, :remote_macro, :imported_function, :imported_macro]

  def start do
    :ets.new(__MODULE__, [:named_table, :public, :set])
    :ets.new(__MODULE__.Impls, [:named_table, :public, :set])
  end

  def references do
    impls = Map.new(:ets.tab2list(__MODULE__.Impls))

    for {{caller, callee, file, line}} <- :ets.tab2list(__MODULE__),
        caller = Map.get(impls, caller, caller),
        caller != callee,
        do: {caller, callee, file, line}
  end

  def trace({:on_module, _bytecode, _}, env) do
    if impl = Module.get_attribute(env.module, :__impl__) do
      :ets.insert(__MODULE__.Impls, {env.module, Keyword.fetch!(impl, :for)})
    end

    :ok
  end

  def trace({kind, meta, module, _name, _arity}, env) when kind in @calls,
    do: record(module, meta, env)

  def trace({:struct_expansion, meta, module, _keys}, env), do: record(module, meta, env)

  def trace({:alias_reference, meta, module}, env), do: record(module, meta, env)

  def trace(_event, _env), do: :ok

  defp record(_module, _meta, %{module: nil}), do: :ok

  defp record(module, meta, env) do
    file = Path.relative_to_cwd(env.file)

    if String.starts_with?(file, "lib/") do
      :ets.insert(__MODULE__, {{env.module, module, file, meta[:line] || env.line}})
    end

    :ok
  end
end
