defmodule Matara.Work.UseCases.AttachmentsTest do
  use Matara.DataCase, async: true

  import Matara.AttachmentsFixtures

  alias Matara.Floors
  alias Matara.Work

  @moduletag :tmp_dir

  setup :attachments_floor

  describe "fetch_input_file/3" do
    test "gives the supplier an input File of its Work Item", ctx do
      {_work_order, root, supplier} = submit_attached(ctx)

      assert {:ok, %{sha256: sha256} = file} =
               Work.fetch_input_file(supplier, to_string(root), String.upcase(ctx.input))

      assert sha256 == ctx.input

      assert {:ok, "input"} =
               Floors.stream_file(file, "", fn chunk, acc -> {:cont, acc <> chunk} end)

      assert {:error, :not_found} = Work.fetch_input_file(supplier, root, ctx.other)
      assert {:error, {:forbidden, message}} = Work.fetch_input_file(ctx.member, root, ctx.input)
      assert message == "Only the Worker of Work Item #{root} can read the input Files of it."

      assert_raise Ecto.Query.CastError, fn ->
        Work.fetch_input_file(supplier, "nope", ctx.input)
      end
    end
  end
end
