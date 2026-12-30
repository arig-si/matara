defmodule MataraWeb.Worker.V1.ReturnFileControllerTest do
  use MataraWeb.ConnCase, async: true

  import Matara.WorkFixtures

  alias Matara.Access

  setup :assigned_work_order

  test "requires worker authentication and exactly one multipart file", ctx do
    path = ~p"/worker/v1/return_files"
    {:ok, %{token: token}} = Access.create_token(%{principal: ctx.supplier.principal})

    part =
      ~s(--boundary\r\nContent-Disposition: form-data; name="file"; filename="report.txt"\r\nContent-Type: text/html\r\n\r\nBytes\r\n)

    end_marker = "--boundary--\r\n"
    conn = put_req_header(ctx.conn, "content-type", "multipart/form-data; boundary=boundary")

    assert conn |> post(path, part <> end_marker) |> json_response(401)
    assert {:ok, _, _} = commit_work_item(ctx.supplier, ctx.root, %{"understanding" => "Ready"})

    conn =
      ctx.conn
      |> authorize(token)
      |> put_req_header("content-type", "multipart/form-data; boundary=boundary")

    assert conn |> post(path, part <> part <> end_marker) |> json_response(400)
    digest = :sha256 |> :crypto.hash("Bytes") |> Base.encode16(case: :lower)

    assert %{"file_sha256" => ^digest} =
             conn |> post(path, part <> end_marker) |> json_response(201)
  end
end
