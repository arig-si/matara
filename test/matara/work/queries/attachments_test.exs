defmodule Matara.Work.Queries.AttachmentsTest do
  use Matara.DataCase, async: true

  import Matara.AttachmentsFixtures

  alias Matara.Floors
  alias Matara.Work

  @moduletag :tmp_dir

  setup :attachments_floor

  describe "attached_files/1" do
    test "a worker reads the Files of its own Work Item", ctx do
      {_work_order, _root, supplier} = submit_attached(ctx)
      stranger = stranger_scope(Matara.Ids.new_work_item_id())

      assert readable?(supplier, ctx.floor.id, ctx.input)
      refute readable?(supplier, ctx.floor.id, ctx.other)
      refute readable?(stranger, ctx.floor.id, ctx.input)
    end

    test "a user reads the Files attached to any Work Item", ctx do
      submit_attached(ctx)

      assert {:ok, %{sha256: sha256}} =
               Floors.fetch_file(
                 ctx.member,
                 ctx.floor.id,
                 ctx.input,
                 Work.attached_files(ctx.member)
               )

      assert sha256 == ctx.input
      refute readable?(ctx.member, ctx.floor.id, ctx.other)
    end
  end
end
