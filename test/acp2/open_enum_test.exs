defmodule ACP2.OpenEnumTest do
  use ExUnit.Case, async: true

  @type_with_idle Ecto.ParameterizedType.init(ACP2.OpenEnum, values: [:idle])

  test "reads a known value as an atom and keeps an unknown one as text" do
    assert {:ok, :idle} = Ecto.Type.cast(@type_with_idle, "idle")
    assert {:ok, "_paused"} = Ecto.Type.cast(@type_with_idle, "_paused")
    assert :error = Ecto.Type.cast(@type_with_idle, 1)
  end
end
