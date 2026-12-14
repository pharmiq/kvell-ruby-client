# frozen_string_literal: true

require 'base64'
require 'openssl'

# Подпись выплаты (POST /v1/orders/payout/sbp). Две схемы Kvell:
# - прежняя: SHA-256 от api_key, JSON тела и ключа выплат payout_secret_key, hex;
# - по документации https://docs.kvell.group/payout/signature/: RSA/SHA-256 (PKCS#1 v1.5) закрытым
#   ключом мерчанта от точного JSON тела с secret_key в конце, Base64. Открытую часть
#   загружает Kvell.
RSpec.describe Kvell::Client do
  include WebMock::API

  around do |example|
    WebMock.enable!
    VCR.turned_off { example.run }
  ensure
    WebMock.reset!
  end

  let(:endpoint) { 'https://api.pay.stage.kvell.group' }
  let(:api_key) { 'shop-api-key' }
  let(:secret_key) { 'shop-secret-key' }
  let(:rsa_key) { OpenSSL::PKey::RSA.new(2048) }
  let(:params) do
    Kvell::Requests::Pay.new do |pay|
      pay.amount = 15_000
      pay.phone = '79991234567'
      pay.bank_id = '100000000008'
      pay.fio = 'Иванов Иван Иванович'
      pay.transaction = '418e6125-6fb6-47d8-83e6-e0bc3ae567c2'
      pay.description = 'Выплата по заявке 1234'
      pay.customer = '79991234567'
    end
  end
  let(:response_body) do
    { id: '3b3c19f4', status: 'processing', transaction: params.transaction, amount: 15_000,
      commission: 90, description: params.description,
      created_at: '2026-12-14T09:15:27.231000+00:00' }.to_json
  end
  let(:requests) { [] }

  before do
    # Клиент берёт незаданные опции из глобальных настроек: у backend там ключи прежнего магазина
    Kvell.configure do |config|
      config.api_endpoint = endpoint
      config.payout_secret_key = nil
      config.payout_private_key = nil
    end
    stub_request(:post, "#{endpoint}/v1/orders/payout/sbp").to_return do |request|
      requests << request
      { status: 200, body: response_body, headers: { 'Content-Type' => 'application/json' } }
    end
  end

  after do
    Kvell.configure do |config|
      config.payout_secret_key = nil
      config.payout_private_key = nil
    end
  end

  def pay_with(**options)
    described_class.new(api_key: api_key, secret_key: secret_key, logger: Logger.new(File::NULL),
                        **options).pay(params)
  end

  def sent
    expect(requests.size).to eq(1)
    requests.first
  end

  def signature_valid?(request, public_key)
    data = "#{request.body.dup.force_encoding('UTF-8')}#{secret_key}"
    signature = Base64.strict_decode64(request.headers['X-Signature'])
    public_key.verify(OpenSSL::Digest.new('SHA256'), signature, data)
  end

  context 'with the merchant RSA key (payout_private_key)' do
    shared_examples 'a payout signed with RSA/SHA-256' do
      it 'signs the exact body sent, with secret_key appended, and returns the payout' do
        result = pay_with(payout_private_key: key_option)

        expect(result).to have_attributes(status: 'processing', transaction: params.transaction,
                                          amount: 15_000)
        expect(sent.headers['X-Api-Key']).to eq(api_key)
        expect(signature_valid?(sent, rsa_key.public_key)).to be(true)
        expect(JSON.parse(sent.body)).to eq(JSON.parse(params.to_json))
        expect(sent.body).not_to include(secret_key)
      end
    end

    context 'when the key is PEM' do
      let(:key_option) { rsa_key.to_pem }

      it_behaves_like 'a payout signed with RSA/SHA-256'
    end

    context 'when the key is PKCS#8 DER in Base64 on one line (as an env variable keeps it)' do
      let(:key_option) { Base64.strict_encode64(rsa_key.private_to_der) }

      it_behaves_like 'a payout signed with RSA/SHA-256'
    end

    context 'when the key is an OpenSSL key object' do
      let(:key_option) { rsa_key }

      it_behaves_like 'a payout signed with RSA/SHA-256'
    end

    it 'signs the bytes OpenSSL signs for the same body (openssl dgst -sha256 -sign in the docs)' do
      pay_with(payout_private_key: rsa_key.to_pem)

      data = "#{sent.body.dup.force_encoding('UTF-8')}#{secret_key}"
      expected = rsa_key.sign(OpenSSL::Digest.new('SHA256'), data)
      expect(Base64.strict_decode64(sent.headers['X-Signature'])).to eq(expected)
    end

    it 'keeps Cyrillic in the body as UTF-8 (no \\u escapes): the signed bytes are the sent ones' do
      pay_with(payout_private_key: rsa_key.to_pem)

      expect(sent.body.dup.force_encoding('UTF-8')).to include('"fio":"Иванов Иван Иванович"')
    end

    it 'sends fio_check when it is set, inside the signed body' do
      params.fio_check = true

      pay_with(payout_private_key: rsa_key.to_pem)

      expect(JSON.parse(sent.body)).to include('fio_check' => true, 'fio' => 'Иванов Иван Иванович')
      expect(signature_valid?(sent, rsa_key.public_key)).to be(true)
    end

    it 'uses the RSA key even when a payout secret key is set globally' do
      Kvell.payout_secret_key = 'previous-shop-payout-key'

      pay_with(payout_private_key: rsa_key.to_pem)

      expect(signature_valid?(sent, rsa_key.public_key)).to be(true)
    end

    it 'refuses a key that is not an RSA private key, without showing it, and sends nothing' do
      expect { pay_with(payout_private_key: 'not-a-key-value') }
        .to raise_error(ArgumentError) { |e| expect(e.message).not_to include('not-a-key-value') }
      expect { pay_with(payout_private_key: rsa_key.public_key.to_pem) }
        .to raise_error(ArgumentError)
      expect(requests).to be_empty
    end
  end

  context 'without the RSA key (previous scheme, payout_secret_key)' do
    it 'signs with SHA-256 of api_key, body and payout_secret_key, as before' do
      pay_with(payout_secret_key: 'payout-secret')

      expect(sent.headers['X-Signature'])
        .to eq(Digest::SHA256.hexdigest("#{api_key}#{params.to_json}payout-secret"))
    end

    it 'sends the same body as before: no fio_check unless it is set' do
      pay_with(payout_secret_key: 'payout-secret')

      expect(sent.body.dup.force_encoding('UTF-8')).to eq(
        '{"amount":15000,"phone":"79991234567","bank_id":"100000000008",' \
        '"fio":"Иванов Иван Иванович","transaction":"418e6125-6fb6-47d8-83e6-e0bc3ae567c2",' \
        '"description":"Выплата по заявке 1234","customer":"79991234567"}',
      )
    end
  end

  describe '.payout_private_key' do
    it 'does not show the key when the client is inspected' do
      client = described_class.new(api_key: api_key, secret_key: secret_key,
                                   payout_private_key: rsa_key.to_pem)

      expect(client.inspect).not_to include('PRIVATE KEY')
    end
  end
end
