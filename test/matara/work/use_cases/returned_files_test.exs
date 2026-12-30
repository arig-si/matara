defmodule Matara.Work.UseCases.ReturnedFilesTest do
  use Matara.DataCase, async: true

  import Matara.AttachmentsFixtures
  import Matara.WorkFixtures

  alias Matara.Access
  alias Matara.Files
  alias Matara.Work
  alias Matara.Work.UseCases.ReturnUpload

  @moduletag :tmp_dir
  setup :attachments_floor

  test "return and cancellation release unused owners without deleting independently held bytes",
       ctx do
    {first, first_id, first_worker} = submit_attached(ctx)
    {second, second_id, second_worker} = submit_attached(ctx)
    assert {:ok, _, _} = commit_work_item(first_worker, first_id, %{"understanding" => "Ready"})
    assert {:ok, _, _} = commit_work_item(second_worker, second_id, %{"understanding" => "Ready"})

    shared = upload(ctx, "report", "shared bytes")
    unused = upload(ctx, "unused", "unused bytes")
    assert {:ok, digest} = Work.stage_return_upload(first_worker, shared)
    assert {:ok, ^digest} = Work.stage_return_upload(first_worker, shared)
    assert {:ok, ^digest} = Work.stage_return_upload(second_worker, shared)
    assert {:ok, unused_digest} = Work.stage_return_upload(second_worker, unused)

    assert [%{file_id: first_file}] = owners(first.id)
    assert [%{file_id: second_file}] = Enum.filter(owners(second.id), &(&1.sha256 == digest))

    assert [%{file_id: unused_file}] =
             Enum.filter(owners(second.id), &(&1.sha256 == unused_digest))

    assert first_file != second_file

    assert {:ok, _, _} = Work.cancel_work_item(ctx.member, first_id, %{})
    assert {:error, {:rule, _}} = Work.stage_return_upload(first_worker, shared)
    assert owners(first.id) == []
    assert %{success: 1} = Oban.drain_queue(queue: :default)
    assert {:error, :not_found} = Files.fetch_file(Access.system_scope(), first_file)

    assert {:ok, _, version} =
             return_work_item(second_worker, second_id, %{
               "result" => "Done",
               "attachments" => [%{"label" => "report.txt", "file_sha256" => digest}]
             })

    assert :ok = Work.await_attachments(second.id, version)
    assert [%{file_id: ^second_file, status: :retained}] = owners(second.id)
    assert %{success: 1} = Oban.drain_queue(queue: :default)
    assert {:error, :not_found} = Files.fetch_file(Access.system_scope(), unused_file)
    assert {:ok, "report.txt", file} = Work.fetch_root_return_file(ctx.member, second.id, 1, 0)

    assert {:ok, "shared bytes"} =
             Files.stream_file(Access.system_scope(), file, "", &append_chunk/2)

    assert {:ok, _, _} = Work.reject_work_item(ctx.member, second_id, %{"reason" => "Again"})
    assert {:error, :not_found} = Work.fetch_root_return_file(ctx.member, second.id, 1, 0)
    assert [%{file_id: ^second_file, status: :retained}] = owners(second.id)
  end

  test "a replaced parent Worker loses child File access before the Work Item projection catches up",
       ctx do
    {order, parent_id, parent} = submit_attached(ctx)
    assert {:ok, _, _} = commit_work_item(parent, parent_id, %{"understanding" => "Ready"})

    assert {:ok, child} =
             create_child(parent, parent_id, %{
               "title" => "Pack",
               "request" => "Pack it",
               "budget_nano" => 40,
               "supplier" => "packer"
             })

    child_worker = worker_scope(child.id)
    assert {:ok, _, _} = commit_work_item(child_worker, child.id, %{"understanding" => "Ready"})

    assert {:ok, digest} =
             Work.stage_return_upload(child_worker, upload(ctx, "child", "delivery"))

    assert {:ok, _, returned_version} =
             Work.return_work_item(child_worker, child.id, %{
               "result" => "Done",
               "attachments" => [%{"label" => "child.txt", "file_sha256" => digest}]
             })

    assert :ok = Work.await_attachments(order.id, returned_version)
    assert {:ok, "child.txt", _} = Work.fetch_child_return_file(parent, child.id, 1, 0)
    stranger = stranger_scope(parent_id)
    {:ok, replacement} = Access.Principal.dump(stranger.principal)
    assert {:ok, _, _} = Work.assign_worker(Access.system_scope(), parent_id, replacement)
    assert {:error, :not_found} = Work.fetch_child_return_file(parent, child.id, 1, 0)
    assert {:ok, "child.txt", _} = Work.fetch_child_return_file(stranger, child.id, 1, 0)
    assert {:error, :forbidden} = Work.stage_return_upload(parent, upload(ctx, "stale", "denied"))
  end

  test "only distinct uploads count toward the per-Attempt limit", ctx do
    {order, root_id, supplier} = submit_attached(ctx)
    assert {:ok, _, _} = commit_work_item(supplier, root_id, %{"understanding" => "Ready"})

    for index <- 1..100 do
      assert {:ok, _} =
               Work.stage_return_upload(supplier, upload(ctx, "report", "report #{index}"))
    end

    assert {:ok, _} = Work.stage_return_upload(supplier, upload(ctx, "copy", "report 1"))

    assert {:error, {:rule, _}} =
             Work.stage_return_upload(supplier, upload(ctx, "extra", "report 101"))

    assert length(owners(order.id)) == 100
  end

  defp upload(ctx, name, bytes) do
    path = Path.join(ctx.tmp_dir, name)
    File.write!(path, bytes)
    %Plug.Upload{path: path, filename: name, content_type: "text/plain"}
  end

  defp owners(order_id), do: Repo.all(from u in ReturnUpload, where: u.work_order_id == ^order_id)
  defp append_chunk(chunk, acc), do: {:cont, acc <> chunk}
end
