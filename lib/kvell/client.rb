# frozen_string_literal: true

require 'json'

require_relative 'client/models'
require_relative 'payout_signature'

module Kvell
  class Client
    include Configurable

    FETCH_BANKS_PATH = '/v1/collections/banks'
    CHECK_PAYMENT_POSSIBILITY_PATH = '/v1/orders/payout/sbp/check'
    CHECK_PAYMENT_POSSIBILITY_STATUS_PATH = '/v1/orders/payout/sbp/check/status'
    PAY_PATH = '/v1/orders/payout/sbp'
    PAYMENT_ORDER_PATH = '/v1/orders/%<transaction>s/operation-certificate/pdf'
    ORDER_PATH = '/v1/orders/%<transaction>s'

    def initialize(options = {})
      CONFIGURATION_OPTIONS.each do |attribute|
        value = options[attribute] || Kvell.send(attribute)
        send("#{attribute}=", value)
      end
      connection
    end

    # @return [Array<Kvell::Responses::Bank>]
    #
    def fetch_banks
      response = http_get(FETCH_BANKS_PATH, headers: { 'X-Api-Key' => api_key })

      JSON.parse(response.body).map do |bank_data|
        Responses::FetchBanks.new(bank_data)
      end
    end

    # @param params [Kvell::Requests::CheckPaymentPossibility] params
    #
    # @return [Kvell::Responses::CheckPaymentPossibility]
    #
    def check_payment_possibility(params)
      headers = {
        'X-Api-Key' => api_key,
        'X-Signature' => signature_header({ phone: params.phone, bank_id: params.bank_id }),
      }
      response = http_post(
        CHECK_PAYMENT_POSSIBILITY_PATH,
        headers: headers,
        body: params.to_json,
      )

      Responses::CheckPaymentPossibility.new(JSON.parse(response.body))
    end

    # @param request_id [String]
    #
    # @return [Kvell::Responses::CheckPaymentPossibilityStatus]
    #
    def check_payment_possibility_status(request_id)
      headers = {
        'X-Api-Key' => api_key,
        'X-Signature' => signature_header({ request_id: request_id }),
      }
      response = http_get(
        "#{CHECK_PAYMENT_POSSIBILITY_STATUS_PATH}/#{request_id}",
        headers: headers,
      )

      Responses::CheckPaymentPossibilityStatus.new(JSON.parse(response.body))
    end

    # Выплата. Подпись по схеме Kvell::PayoutSignature: RSA, если задан payout_private_key,
    # иначе прежняя
    #
    # @param params [Kvell::Requests::Pay]
    #
    # @return [Kvell::Responses::Pay]
    #
    # @raise [ArgumentError] payout_private_key задан, но это не закрытый RSA-ключ
    #
    def pay(params)
      # Тело сериализуется один раз: подписывается ровно та строка, что уходит в API
      body = params.to_json
      headers = { 'X-Api-Key' => api_key, 'X-Signature' => payout_signature.call(body) }
      response = http_post(PAY_PATH, headers: headers, body: body)

      Responses::Pay.new(JSON.parse(response.body))
    end

    # @param transaction [String] номер транзакции, отправленный в pay
    #
    # @return [Kvell::Responses::PaymentOrder]
    #
    def fetch_payment_order(transaction)
      Responses::PaymentOrder.new(get_by_transaction(PAYMENT_ORDER_PATH, transaction))
    end

    # Состояние операции по номеру транзакции. Ответ pay не означает, что выплата выполнена: Kvell
    # обрабатывает её асинхронно, итог (completed или canceled) нужно получать этим запросом.
    #
    # @param transaction [String] номер транзакции, отправленный в pay
    #
    # @return [Kvell::Responses::Order]
    #
    # @raise [Faraday::ResourceNotFound] операции с таким номером в Kvell нет
    #
    def fetch_order(transaction)
      Responses::Order.new(get_by_transaction(ORDER_PATH, transaction))
    end

    # Ключи и закрытый ключ выплат в консоли и логах не показываются
    def inspect = "#<#{self.class.name} api_endpoint=#{api_endpoint.inspect}>"

    private

    # GET-запрос, подписанный номером транзакции
    #
    # @return [Hash] разобранное тело ответа
    #
    def get_by_transaction(path, id)
      headers = { 'X-Api-Key' => api_key, 'X-Signature' => signature_header(transaction: id) }

      JSON.parse(http_get(format(path, transaction: id), headers: headers).body)
    end

    def connection
      @connection ||= Faraday.new(url: api_endpoint) do |connection|
        setup_timeouts!(connection)
        setup_error_handling!(connection)
        setup_log_filters!(connection)
        setup_headers!(connection)

        connection.adapter(Faraday.default_adapter)
      end
    end

    def setup_timeouts!(connection)
      connection.options.open_timeout = open_timeout
      connection.options.timeout = read_timeout
    end

    def setup_error_handling!(connection)
      connection.response(:raise_error)
    end

    def setup_log_filters!(connection)
      options = { headers: true, bodies: true, log_level: :debug }
      connection.response(:logger, logger, options) do |logger|
        logger.filter(/(X-Api-Key: )([^&]+)/, '\1[FILTERED]')
      end
    end

    def setup_headers!(connection)
      connection.headers['Content-Type'] = 'application/json'
    end

    def signature_header(data)
      Digest::SHA256.hexdigest("#{api_key}#{data.values.join}#{secret_key}")
    end

    def payout_signature
      @payout_signature ||= PayoutSignature.new(**options.slice(*PayoutSignature::OPTIONS))
    end

    def http_post(resource, body:, headers: {})
      connection.post do |request|
        request.url(resource)
        request.headers.merge!(headers)
        request.body = body
      end
    end

    def http_get(resource, params: {}, headers: {})
      connection.get do |request|
        request.url(resource)
        request.headers.merge!(headers)
        request.params = params
      end
    end
  end
end
