defmodule AshStoreroom.SignatureTest do
  # The settings sit in the application environment, so these run one by one.
  use AshStoreroom.Case, async: false

  alias AshStoreroom.{Error, Hmac, IdToken}

  @shop "a.myshopify.com"
  @bad_secrets [nil, "", "   ", "fifteen-bytes-x", String.duplicate(" ", 20)]

  # A token signed by hand, so these tests do not rest on the library's own
  # helper. Shape from shopify.dev, "ID tokens".
  defp token(
         claims \\ %{},
         secret \\ TestApp.secret(),
         header \\ %{"alg" => "HS256", "typ" => "JWT"}
       ) do
    now = System.system_time(:second)

    claims =
      Map.merge(
        %{
          "iss" => "https://#{@shop}/admin",
          "dest" => "https://#{@shop}",
          "aud" => "test-client-id",
          "sub" => "42",
          "exp" => now + 60,
          "nbf" => now - 1,
          "iat" => now - 1,
          "jti" => "f8912129-1af6-4cad-9ca3-76b0f7621087",
          "sid" => "aaea182f2732d44c23057c0fea584021"
        },
        claims
      )

    signed = encode(header) <> "." <> encode(claims)
    signed <> "." <> url64(:crypto.mac(:hmac, :sha256, secret, signed))
  end

  defp encode(map), do: map |> JSON.encode!() |> url64()
  defp url64(bytes), do: Base.url_encode64(bytes, padding: false)

  defp refused(token, app \\ TestApp) do
    assert {:error, %Error{reason: reason}} = IdToken.verify(app, token)
    reason
  end

  describe "IdToken.verify/2" do
    test "a valid token names the store and the staff member" do
      assert {:ok, %IdToken{shop: @shop, staff_id: "42"}} = IdToken.verify(TestApp, token())
    end

    test "a token for another app is refused" do
      assert refused(token(%{"aud" => "other-client-id"})) == :invalid_token
      # Right audience, but signed with the other app's secret.
      assert refused(token(%{}, "other-client-secret-77aa31")) == :invalid_token
      # The two apps on this server do not read each other's tokens.
      assert refused(token(), OtherTestApp) == :invalid_token
    end

    test "an expired token and one from the future are refused" do
      now = System.system_time(:second)
      assert refused(token(%{"exp" => now - 8})) == :expired_token
      assert refused(token(%{"nbf" => now + 8})) == :invalid_token
      # Shopify's clock and ours may differ by a few seconds.
      assert {:ok, _} = IdToken.verify(TestApp, token(%{"nbf" => now + 2}))
    end

    test "only an HS256 signature counts" do
      [header, claims, _] = String.split(token(), ".")
      none = encode(%{"alg" => "none"}) <> "." <> claims

      assert refused(none <> ".") == :invalid_token
      assert refused(none <> "." <> url64("x")) == :invalid_token
      assert refused(header <> "." <> claims <> ".") == :invalid_token

      # Signed with the right secret, but the header says something else.
      for alg <- ["none", "HS512", "RS256", "hs256", nil] do
        assert refused(token(%{}, TestApp.secret(), %{"alg" => alg})) == :invalid_token
      end
    end

    test "a token whose store does not match itself is refused" do
      for claims <- [
            %{"iss" => "https://b.myshopify.com/admin"},
            %{"dest" => "https://b.myshopify.com"},
            %{"iss" => "https://#{@shop}"},
            %{"iss" => "https://#{@shop}/admin/"},
            %{"dest" => "http://#{@shop}", "iss" => "http://#{@shop}/admin"},
            %{"dest" => "https://evil.com", "iss" => "https://evil.com/admin"},
            %{"dest" => "https://#{@shop}\n", "iss" => "https://#{@shop}\n/admin"},
            %{"dest" => nil},
            %{"dest" => %{}}
          ] do
        assert refused(token(claims)) == :invalid_token, inspect(claims)
      end
    end

    test "a token with a claim missing or of the wrong kind is refused" do
      for claims <- [
            %{"exp" => nil},
            %{"exp" => "9999999999"},
            %{"nbf" => nil},
            %{"aud" => nil},
            %{"aud" => ["test-client-id"]},
            %{"sub" => nil},
            %{"sub" => ""}
          ] do
        assert refused(token(claims)) == :invalid_token, inspect(claims)
      end
    end

    test "anything that is not a compact token is refused" do
      good = token()

      for bad <- [
            nil,
            "",
            "a.b",
            "a.b.c.d",
            good <> "=",
            good <> "\n",
            " " <> good,
            String.replace(good, ".", "..", global: false),
            <<255, 254>>,
            %{},
            # Signed well, but far larger than any token Shopify makes.
            token(%{"sid" => String.duplicate("a", 10_000)})
          ] do
        assert refused(bad) == :invalid_token
      end
    end

    test "a missing or short secret refuses every token" do
      for secret <- @bad_secrets do
        change_settings(TestApp, client_secret: secret)
        assert refused(token(%{}, secret || "")) == :not_configured
      end

      change_settings(TestApp, client_secret: TestApp.secret())
      assert {:ok, _} = IdToken.verify(TestApp, token())
    end
  end

  test "a newline after the secret in the settings does no harm" do
    change_settings(TestApp, client_secret: TestApp.secret() <> "\n")
    assert {:ok, _} = IdToken.verify(TestApp, token())
  end

  describe "Hmac.verify/3" do
    @body ~s({"id": 1})

    defp sign(body, secret), do: Base.encode64(:crypto.mac(:hmac, :sha256, secret, body))

    defp hmac_refused(body, signature) do
      assert {:error, %Error{reason: reason}} = Hmac.verify(TestApp, body, signature)
      reason
    end

    test "Shopify's signature passes and any other is refused" do
      good = sign(@body, TestApp.secret())
      assert :ok = Hmac.verify(TestApp, @body, good)

      assert hmac_refused(@body <> " ", good) == :invalid_signature
      assert hmac_refused(@body, sign(@body, "other-client-secret-77aa31")) == :invalid_signature
      assert hmac_refused(@body, "") == :invalid_signature
      assert hmac_refused(@body, nil) == :invalid_signature
      assert hmac_refused(@body, [good]) == :invalid_signature
      assert hmac_refused(@body, good <> "\n") == :invalid_signature
    end

    test "a missing or short secret refuses every webhook" do
      for secret <- @bad_secrets do
        change_settings(TestApp, client_secret: secret)
        assert hmac_refused(@body, sign(@body, secret || "")) == :not_configured
      end

      change_settings(TestApp, client_secret: TestApp.secret())
      assert :ok = Hmac.verify(TestApp, @body, sign(@body, TestApp.secret()))
    end
  end

  describe "while the client secret is being changed" do
    @old "old-client-secret-1b2c3d4e"

    test "both secrets are accepted" do
      change_settings(TestApp, old_client_secret: @old)

      for secret <- [TestApp.secret(), @old] do
        assert {:ok, _} = IdToken.verify(TestApp, token(%{}, secret))
        assert :ok = Hmac.verify(TestApp, "{}", sign("{}", secret))
      end

      assert refused(token(%{}, "a-third-client-secret-xx")) == :invalid_token
    end

    test "the log says when the old secret was used, without printing it" do
      change_settings(TestApp, old_client_secret: @old)

      {_, log} = with_all_logs(fn -> Hmac.verify(TestApp, "{}", sign("{}", @old)) end)
      assert log =~ "old client secret"
      refute log =~ @old

      {_, log} =
        with_all_logs(fn -> Hmac.verify(TestApp, "{}", sign("{}", TestApp.secret())) end)

      refute log =~ "old client secret"
    end

    test "a blank or short old secret is no secret" do
      for old <- @bad_secrets do
        change_settings(TestApp, old_client_secret: old)
        assert refused(token(%{}, old || "")) == :invalid_token
        assert hmac_refused("{}", sign("{}", old || "")) == :invalid_signature
        assert {:ok, _} = IdToken.verify(TestApp, token())
      end
    end
  end

  describe "AshStoreroom.Test" do
    test "makes tokens and signatures the library accepts" do
      token = AshStoreroom.Test.id_token(TestApp, @shop)
      assert {:ok, %IdToken{shop: @shop, staff_id: "1"}} = IdToken.verify(TestApp, token)

      expired = AshStoreroom.Test.id_token(TestApp, @shop, %{"exp" => 1})
      assert refused(expired) == :expired_token

      body = JSON.encode!(%{id: 1})
      assert :ok = Hmac.verify(TestApp, body, AshStoreroom.Test.sign(TestApp, body))
    end
  end
end
