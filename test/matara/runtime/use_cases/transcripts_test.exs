defmodule Matara.Runtime.UseCases.TranscriptsTest do
  use Matara.DataCase, async: true

  alias Ecto.Query.CastError
  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.Revisions
  alias Matara.Runtime

  @cap 64 * 1024 * 1024
  @cut ~s({"kind":"cut","reason":"transcript over 64 MB"}\n)

  setup do
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    viewer = Accounts.scope_for_user(AcceptanceFixtures.user(:viewer))
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Transcripts"})
    {:ok, %{data: [group]}} = Revisions.list_groups(owner, floor.default_revision_id, %{})

    {:ok, _station} =
      ByID.create_station(owner, floor.default_revision_id, %{
        "group_id" => group.id,
        "name" => "lead"
      })

    {:ok, work_order, _version} =
      submit_work_order(member, %{
        "floor_id" => floor.id,
        "title" => "Delivery",
        "request" => "Deliver",
        "budget_nano" => 100
      })

    root = to_string(work_order.root_work_item_id)

    %{
      owner: owner,
      member: member,
      viewer: viewer,
      root: root,
      supplier: worker_scope(root)
    }
  end

  defp read(ctx, attempt \\ nil) do
    {:ok, body} = Runtime.read_transcript(ctx.viewer, ctx.root, attempt)
    IO.iodata_to_binary(body)
  end

  describe "read_transcript/3" do
    test "reads the parts of each attempt in order", ctx do
      transcript_part_fixture(ctx.root, %{jsonl: "one\n"})
      transcript_part_fixture(ctx.root, %{jsonl: "two\n", attempt: 2})
      transcript_part_fixture(ctx.root, %{jsonl: "late\n"})

      assert read(ctx) ==
               ~s({"kind":"attempt","attempt":1}\none\nlate\n) <>
                 ~s({"kind":"attempt","attempt":2}\ntwo\n)

      assert read(ctx, "1") == "one\nlate\n"
      assert read(ctx, "3") == ""
    end

    test "ends every read of a full transcript with the cut", ctx do
      transcript_part_fixture(ctx.root, %{jsonl: "head\n", size: @cap})

      assert read(ctx) == ~s({"kind":"attempt","attempt":1}\nhead\n) <> @cut
      assert read(ctx, "1") == "head\n" <> @cut
    end

    test "lets only users read", ctx do
      for scope <- [ctx.owner, ctx.member, ctx.viewer],
          do: assert({:ok, []} = Runtime.read_transcript(scope, ctx.root, nil))

      assert {:error, {:forbidden, message}} =
               Runtime.read_transcript(ctx.supplier, ctx.root, nil)

      assert message == "Only a user can read the Transcript of Work Item #{ctx.root}."

      assert_raise CastError, fn -> Runtime.read_transcript(ctx.owner, "nope", nil) end
      assert {:error, changeset} = Runtime.read_transcript(ctx.owner, ctx.root, "0")
      assert %{attempt: _} = errors_on(changeset)
    end
  end
end
