defmodule MataraWeb.Work.ReturnFileControllerTest do
  use MataraWeb.ConnCase, async: true

  import Matara.AttachmentsFixtures
  import Matara.WorkFixtures

  alias Matara.Work

  @moduletag :tmp_dir
  setup :attachments_floor

  test "downloads an independently held input under the sanitized delivery label", ctx do
    {order, root_id, supplier} = submit_attached(ctx)
    assert {:ok, _, _} = commit_work_item(supplier, root_id, %{"understanding" => "Ready"})

    assert {:ok, _, version} =
             return_work_item(supplier, root_id, %{
               "result" => "Done",
               "attachments" => [
                 %{"label" => "../folder\\résu\r\nmé.txt", "file_sha256" => ctx.input}
               ]
             })

    assert :ok = Work.await_attachments(order.id, version)

    conn =
      ctx.conn
      |> log_in_user(ctx.member.user)
      |> get(~p"/orders/#{order.id}/returns/1/0/download")

    assert response(conn, 200) == "input"
    assert get_resp_header(conn, "content-type") == ["application/octet-stream"]
    assert [disposition] = get_resp_header(conn, "content-disposition")
    assert disposition =~ "filename*=UTF-8''r%C3%A9sum%C3%A9.txt"
    refute disposition =~ "folder"
    refute disposition =~ "%0D"
    refute disposition =~ "%0A"
  end
end
