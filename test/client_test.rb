# frozen_string_literal: true

require 'minitest/autorun'
require 'minitest/mock'
require 'spgateway'

# Responses are stubbed at Net::HTTP.post_form; the bodies mirror what NewebPay and the Akamai edge
# in front of it actually returned (see skid's unparsable_response_spec).
class ClientTest < Minitest::Test
  FakeResponse = Struct.new(:code, :body)

  AKAMAI_PAGE = <<~HTML
    <HTML><HEAD>
    <TITLE>Access Denied</TITLE>
    </HEAD><BODY>
    <H1>Access Denied</H1>
    Reference&#32;&#35;18&#46;5c2e1d17&#46;1733456789&#46;2a1b3c4d
    </BODY>
    </HTML>
  HTML
  BIG5_PAGE = "<HTML><HEAD><TITLE>\xA8t\xB2\xCE\xBA\xFB\xC5@\xA4\xA4</TITLE></HEAD></HTML>".b
  META_PAGE = '<html><head><meta http-equiv="Content-Type" content="text/html"></head></html>'
  API_FAILURE = "Status=TRA10021&Message=#{URI.encode_www_form_component('該筆交易不存在')}".b

  def client
    Spgateway::Client.new(merchant_id: 'MS1', hash_key: 'a' * 32, hash_iv: 'b' * 16, mode: :test)
  end

  CALLS = {
    deauthorize: ->(c) { c.credit_card_deauthorize_by_merchant_order_no(MerchantOrderNo: 'A_1', Amt: 100) },
    collect_refund: lambda { |c|
      c.credit_card_collect_refund_by_merchant_order_no(MerchantOrderNo: 'A_1', Amt: 100, CloseType: 2)
    },
    query_trade_info: ->(c) { c.query_trade_info(MerchantOrderNo: 'A_1', Amt: 100) }
  }.freeze

  def respond_with(code, body, &block)
    Net::HTTP.stub(:post_form, FakeResponse.new(code, body), &block)
  end

  CALLS.each do |name, call|
    define_method("test_#{name}_parses_an_api_response") do
      result = respond_with('200', API_FAILURE) { call.(client) }

      assert_equal 'TRA10021', result['Status']
      assert_equal '該筆交易不存在', result['Message']
    end

    define_method("test_#{name}_raises_unexpected_response_on_an_html_page") do
      error = assert_raises(Spgateway::UnexpectedResponse) do
        respond_with('403', AKAMAI_PAGE.b) { call.(client) }
      end

      assert_equal '403', error.http_status
      assert_includes error.body, 'Access Denied'
      assert_equal 'response is not in API format (HTTP 403)', error.message
    end

    define_method("test_#{name}_raises_unexpected_response_on_a_page_that_is_not_utf8") do
      error = assert_raises(Spgateway::UnexpectedResponse) do
        respond_with('200', BIG5_PAGE) { call.(client) }
      end

      assert error.body.valid_encoding?, 'body must be valid UTF-8 so a caller can store it in jsonb'
      assert error.body.start_with?('<HTML><HEAD><TITLE>')
    end

    define_method("test_#{name}_raises_unexpected_response_on_a_page_with_attributes") do
      assert_raises(Spgateway::UnexpectedResponse) do
        respond_with('200', META_PAGE.b) { call.(client) }
      end
    end

    define_method("test_#{name}_returns_a_json_api_error_as_a_failure") do
      # Cancel / Close answer in JSON when NewebPay cannot read PostData_ (unknown store, wrong key),
      # because it cannot see RespondType: a definite failure, not an unknown result.
      body = '{"Status":"TRA10001","Message":"商店資料取得失敗","Result":{"CheckCode":"82D4"}}'.b
      result = respond_with('200', body) { call.(client) }

      assert_equal 'TRA10001', result['Status']
      assert_equal '商店資料取得失敗', result['Message']
      assert_equal '82D4', result['CheckCode']
    end

    define_method("test_#{name}_keeps_a_value_containing_equals_signs_whole") do
      result = respond_with('200', 'Status=SUCCESS&Message=a=b&CheckCode=AB%3D%3D'.b) { call.(client) }

      assert_equal 'a=b', result['Message']
      assert_equal 'AB==', result['CheckCode']
    end

    define_method("test_#{name}_keeps_an_empty_value_as_nil_like_1_0_10") do
      result = respond_with('200', 'Status=SUCCESS&Message=&ECI=&Amt=100'.b) { call.(client) }

      assert_nil result['Message']
      assert_nil result['ECI']
      assert_equal '100', result['Amt']
    end

    define_method("test_#{name}_parses_a_raw_utf8_success_with_many_fields") do
      body = "Status=SUCCESS&Message=授權成功&MerchantID=MS1&Amt=100&TradeNo=19071913412243081&MerchantOrderNo=A_1".b
      result = respond_with('200', body) { call.(client) }

      assert_equal 'SUCCESS', result['Status']
      assert_equal '授權成功', result['Message']
      assert_equal Encoding::UTF_8, result['Message'].encoding
      assert_equal 'A_1', result['MerchantOrderNo']
    end

    define_method("test_#{name}_keeps_an_api_response_with_raw_bytes_that_are_not_utf8") do
      result = respond_with('200', "Status=TRA10021&Message=\xA8t\xB2\xCE".b) { call.(client) }

      assert_equal 'TRA10021', result['Status']
      assert result['Message'].valid_encoding?
    end

    define_method("test_#{name}_raises_unexpected_response_on_an_empty_body") do
      assert_raises(Spgateway::UnexpectedResponse) { respond_with('502', ''.b) { call.(client) } }
      assert_raises(Spgateway::UnexpectedResponse) { respond_with('502', nil) { call.(client) } }
    end

    define_method("test_#{name}_raises_unexpected_response_on_a_page_that_happens_to_carry_status") do
      page = "<a href='/x?a=1&Status=2'>link</a>".b
      assert_raises(Spgateway::UnexpectedResponse) { respond_with('200', page) { call.(client) } }
    end

    define_method("test_#{name}_keeps_an_api_response_whose_message_is_not_utf8") do
      result = respond_with('200', 'Status=TRA10021&Message=%A8t%B2%CE'.b) { call.(client) }

      assert_equal 'TRA10021', result['Status']
      assert result['Message'].valid_encoding?
    end
  end

  def test_unexpected_response_can_be_raised_like_any_error
    error = assert_raises(Spgateway::UnexpectedResponse) { raise Spgateway::UnexpectedResponse }

    assert_nil error.http_status
  end
end
