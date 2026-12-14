# frozen_string_literal: true

require 'net/http'
require 'json'
require 'cgi'
require 'digest'
require 'spgateway/errors'
require 'spgateway/helpers'
require 'spgateway/core_ext/hash'

module Spgateway
  class Client # :nodoc:
    include Spgateway::Helpers

    TRANSACTION_API_ENDPOINTS = {
      test: 'https://ccore.newebpay.com/API/QueryTradeInfo',
      production: 'https://core.newebpay.com/API/QueryTradeInfo'
    }.freeze
    CREDITCARD_COLLECT_REFUND_API_ENDPOINTS = {
      test: 'https://ccore.newebpay.com/API/CreditCard/Close',
      production: 'https://core.newebpay.com/API/CreditCard/Close'
    }.freeze
    CREDITCARD_DEAUTHORIZE_API_ENDPOINTS = {
      test: 'https://ccore.newebpay.com/API/CreditCard/Cancel',
      production: 'https://core.newebpay.com/API/CreditCard/Cancel'
    }.freeze
    SUBSCRIPTION_ALTERSTATUS_API_ENDPOINT = {
      test: 'https://ccore.newebpay.com/MPG/period/AlterStatus',
      production: 'https://core.newebpay.com/MPG/period/AlterStatus'
    }.freeze
    NEED_CHECK_VALUE_APIS = [
      :query_trade_info # Transaction API
    ].freeze

    attr_reader :options

    def initialize(options = {})
      @options = { mode: :production }.merge!(options)

      case @options[:mode]
      when :test, :production
        option_required! :merchant_id, :hash_key, :hash_iv
      else
        raise InvalidMode, %(option :mode is either :test or :production)
      end

      @options.freeze
    end

    def generate_mpg_params(params = {})
      param_required! params, %i[MerchantOrderNo Amt ItemDesc Email LoginType]

      post_params = {
        RespondType: 'String',
        TimeStamp: Time.now.to_i,
        Version: '1.2'
      }.merge!(params)

      generate_params(:mpg, post_params)
    end

    def query_trade_info(params = {})
      param_required! params, %i[MerchantOrderNo Amt]

      post_params = {
        Version: '1.1',
        RespondType: 'String',
        TimeStamp: Time.now.to_i
      }.merge!(params)

      res = request :query_trade_info, post_params
      parse_api_response res
    end

    def credit_card_deauthorize(params = {})
      param_required! params, %i[Amt IndexType]

      if params[:MerchantOrderNo].nil? && params[:TradeNo].nil?
        raise MissingOption,
              %(One of the following param is required: MerchantOrderNo, TradeNo)
      end

      post_params = {
        RespondType: 'String',
        Version: '1.0',
        TimeStamp: Time.now.to_i
      }.merge!(params)

      post_params.delete_if { |_, value| value.nil? }

      res = request :credit_card_deauthorize, post_params
      parse_api_response res
    end

    def credit_card_deauthorize_by_merchant_order_no(params = {})
      param_required! params, %i[Amt MerchantOrderNo]

      post_params = {
        IndexType: 1
      }.merge!(params)

      credit_card_deauthorize post_params
    end

    def credit_card_deauthorize_by_trade_no(params = {})
      param_required! params, %i[Amt TradeNo]

      post_params = {
        IndexType: 2
      }.merge!(params)

      credit_card_deauthorize post_params
    end

    def credit_card_collect_refund(params = {})
      param_required! params, %i[Amt IndexType CloseType]

      if params[:MerchantOrderNo].nil? && params[:TradeNo].nil?
        raise MissingOption,
              %(One of the following param is required: MerchantOrderNo, TradeNo)
      end

      post_params = {
        RespondType: 'String',
        Version: '1.0',
        TimeStamp: Time.now.to_i
      }.merge!(params)

      res = request :credit_card_collect_refund, post_params
      parse_api_response res
    end

    def credit_card_collect_refund_by_merchant_order_no(params = {})
      param_required! params, %i[Amt MerchantOrderNo CloseType]

      post_params = {
        IndexType: 1
      }.merge!(params)

      credit_card_collect_refund post_params
    end

    def credit_card_collect_refund_by_trade_no(params = {})
      param_required! params, %i[Amt TradeNo CloseType]

      post_params = {
        IndexType: 1
      }.merge!(params)

      credit_card_collect_refund post_params
    end

    def generate_credit_card_period_params(params = {})
      param_required! params, %i[
        MerchantOrderNo
        ProdDesc
        PeriodAmt
        PeriodAmtMode
        PeriodType
        PeriodPoint
        PeriodStartType
        PeriodTimes
      ]

      generate_params(:credit_card_period, {
        RespondType: 'String',
        TimeStamp: Time.now.to_i,
        Version: '1.0'
      }.merge!(params))
    end

    private

    API_STATUS = /\A[A-Z0-9_]+\z/.freeze

    # RespondType 'String' answers are query strings that carry Status; when NewebPay cannot read
    # PostData_ it cannot see RespondType and answers an error in JSON instead. Anything else (an
    # HTML error page, a body in another encoding) raises instead of parsing into a Hash without
    # Status. Invalid UTF-8 bytes, raw or percent-encoded, are scrubbed (lossy) so the result can
    # be stored as JSON.
    def parse_api_response(res)
      body = res.body.to_s.dup.force_encoding('UTF-8').scrub
      result = body.start_with?('{') ? parse_json_response(body) : parse_query_string_response(body)
      raise UnexpectedResponse.new(res.code, body) unless result['Status'].to_s.match?(API_STATUS)

      result
    end

    # An empty value stays nil, as it was before 1.0.11.
    def parse_query_string_response(body)
      body.split('&').reject(&:empty?).to_h do |pair|
        key, value = URI::DEFAULT_PARSER.unescape(pair).scrub.split('=', 2)
        [key, value.nil? || value.empty? ? nil : value]
      end
    end

    # Result is flattened so the keys match the String format.
    def parse_json_response(body)
      json = JSON.parse(body)
      return {} unless json.is_a?(Hash)

      result = json.reject { |key, _| key == 'Result' }
      result.merge!(json['Result']) if json['Result'].is_a?(Hash)
      result
    rescue JSON::ParserError
      {}
    end

    def request(type, params = {})
      case type
      when :query_trade_info
        api_url = TRANSACTION_API_ENDPOINTS[@options[:mode]]
      when :credit_card_deauthorize
        api_url = CREDITCARD_DEAUTHORIZE_API_ENDPOINTS[@options[:mode]]
      when :credit_card_collect_refund
        api_url = CREDITCARD_COLLECT_REFUND_API_ENDPOINTS[@options[:mode]]
      when :change_subscription_status
        api_url = SUBSCRIPTION_ALTERSTATUS_API_ENDPOINT[@options[:mode]]
      end

      post_params = if NEED_CHECK_VALUE_APIS.include?(type)
                      generate_params(type, params)
                    else
                      {
                        MerchantID_: @options[:merchant_id],
                        PostData_: encode_post_data(URI.encode_www_form(params))
                      }
                    end

      Net::HTTP.post_form URI(api_url), post_params
    end
  end
end
