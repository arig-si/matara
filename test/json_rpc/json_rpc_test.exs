defmodule JSONRPCTest do
  use ExUnit.Case, async: true

  alias JSONRPC.Error
  alias JSONRPC.Notification
  alias JSONRPC.Request
  alias JSONRPC.Result

  defp message(fields), do: Map.put(fields, "jsonrpc", "2.0")

  test "decodes JSON and answers anything else with a parse error" do
    assert {:ok, %{"id" => 1}} = JSONRPC.decode(~s({"id":1}))
    assert {:ok, [1]} = JSONRPC.decode("[1]")

    assert {:error, %Error{id: nil, code: -32_700, message: "Parse error", data: nil}} =
             JSONRPC.decode("{")
  end

  test "parses requests and notifications, reading missing params as an empty map" do
    assert {:ok, %Request{id: 1, method: "m", params: %{"a" => 1}}} =
             JSONRPC.parse(message(%{"id" => 1, "method" => "m", "params" => %{"a" => 1}}))

    assert {:ok, %Request{id: "one", params: params}} =
             JSONRPC.parse(message(%{"id" => "one", "method" => "m"}))

    assert params == %{}

    assert {:ok, %Notification{method: "m", params: params}} =
             JSONRPC.parse(message(%{"method" => "m"}))

    assert params == %{}
  end

  test "accepts an object or an array as params and reads null as an empty map" do
    for {sent, read} <- [{%{"a" => 1}, %{"a" => 1}}, {[1], [1]}, {nil, %{}}] do
      assert {:ok, %Request{params: ^read}} =
               JSONRPC.parse(message(%{"id" => 1, "method" => "m", "params" => sent}))

      assert {:ok, %Notification{params: ^read}} =
               JSONRPC.parse(message(%{"method" => "m", "params" => sent}))
    end
  end

  test "parses results and errors" do
    assert {:ok, %Result{id: 1, result: nil}} =
             JSONRPC.parse(message(%{"id" => 1, "result" => nil}))

    assert {:ok, %Error{id: "one", code: -32_000, message: "no", data: [1]}} =
             JSONRPC.parse(
               message(%{
                 "id" => "one",
                 "error" => %{"code" => -32_000, "message" => "no", "data" => [1]}
               })
             )

    assert {:ok, %Error{id: nil}} =
             JSONRPC.parse(
               message(%{
                 "id" => nil,
                 "error" => %{"code" => -32_700, "message" => "Parse error"}
               })
             )
  end

  test "answers a broken request with its id when it is readable" do
    for {broken, id} <- [
          {%{"id" => 1, "method" => "m"}, 1},
          {message(%{"id" => "one", "method" => 2}), "one"},
          {message(%{"id" => 1, "method" => "m", "result" => %{}}), 1},
          {message(%{"id" => 1}), 1},
          {message(%{"id" => nil, "method" => "m"}), nil},
          {message(%{"id" => 1.5, "method" => "m"}), nil},
          {message(%{"id" => 1, "method" => "m", "params" => "p"}), 1},
          {message(%{"id" => "one", "method" => "m", "params" => false}), "one"},
          {message(%{"method" => "m", "params" => 1}), nil},
          {%{}, nil},
          {[message(%{"id" => 1, "method" => "m"})], nil},
          {"m", nil}
        ] do
      assert {:error, %Error{id: ^id, code: -32_600, message: "Invalid Request"}} =
               JSONRPC.parse(broken)
    end
  end

  test "has nothing to answer a broken reply with" do
    for broken <- [
          %{"id" => 1, "result" => %{}},
          message(%{"result" => %{}}),
          message(%{"id" => nil, "result" => %{}}),
          message(%{"id" => 1, "result" => %{}, "error" => %{"code" => 1}}),
          message(%{"id" => 1, "error" => "no"}),
          message(%{"id" => 1, "error" => %{"code" => "1"}}),
          message(%{"error" => %{"code" => 1}})
        ] do
      assert {:error, :invalid_response} = JSONRPC.parse(broken)
    end
  end

  test "encodes each message" do
    for {struct, fields} <- [
          {%Request{id: 1, method: "m"}, %{"id" => 1, "method" => "m", "params" => %{}}},
          {%Notification{method: "m", params: %{a: 1}},
           %{"method" => "m", "params" => %{"a" => 1}}},
          {%Result{id: "one", result: nil}, %{"id" => "one", "result" => nil}},
          {Error.new(nil, :internal_error),
           %{"id" => nil, "error" => %{"code" => -32_603, "message" => "Internal error"}}},
          {%{Error.new(1, :invalid_params) | data: %{a: 1}},
           %{
             "id" => 1,
             "error" => %{"code" => -32_602, "message" => "Invalid params", "data" => %{"a" => 1}}
           }}
        ] do
      assert JSON.decode!(JSONRPC.encode(struct)) == message(fields)
    end
  end

  test "builds the standard method not found error" do
    assert %Error{id: 1, code: -32_601, message: "Method not found"} =
             Error.new(1, :method_not_found)
  end
end
