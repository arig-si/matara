# A compiler tracer that records every reference from a module under `lib/` to
# another module. `mix matara.arch.check` loads this file at run time. It is a
# script because that task recompiles the whole project, which would unload a
# tracer compiled as part of it.
defmodule Matara.Arch.ReferenceTracer do
  @moduledoc false

  @calls [:remote_function, :remote_macro, :imported_function, :imported_macro]

  def start do
    :ets.new(__MODULE__, [:named_table, :public, :set])
    :ets.new(__MODULE__.Impls, [:named_table, :public, :set])
  end

  @doc """
  The recorded `{caller, callee, file, line}` tuples. A protocol implementation,
  such as a derived `Inspect`, counts as the module it is implemented for.
  """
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

  # Function and macro calls.
  def trace({kind, meta, module, _name, _arity}, env) when kind in @calls,
    do: record(module, meta, env)

  def trace({:struct_expansion, meta, module, _keys}, env), do: record(module, meta, env)

  # A module name used as a value: query sources, associations, `defdelegate`
  # targets and arguments.
  def trace({:alias_reference, meta, module}, env), do: record(module, meta, env)

  # `alias`, `import` and `require` lines are not sites. Each use of what they
  # bring in is traced, and an unused alias or import is a compiler warning.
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
