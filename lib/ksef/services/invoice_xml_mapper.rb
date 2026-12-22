# frozen_string_literal: true

require "bigdecimal"
require "rexml/document"

module Ksef
  module Services
    class InvoiceXmlMapper
      # FA(3) splits zero-rated sales into three subtotals. P_14_*W is VAT
      # converted to PLN, so counting it again would mix currencies.
      FA_NET_FIELDS = %w[
        P_13_1 P_13_2 P_13_3 P_13_4 P_13_5 P_13_6 P_13_6_1 P_13_6_2 P_13_6_3
        P_13_7 P_13_8 P_13_9 P_13_10 P_13_11
      ].freeze
      FA_VAT_FIELDS = %w[P_14_1 P_14_2 P_14_3 P_14_4 P_14_5].freeze

      def initialize(ksef_number:)
        @ksef_number = ksef_number
      end

      def call(xml)
        doc = parse_document(xml)
        items = extract_items(doc)

        seller = {
          "name" => text_from_paths(doc, [ %w[Podmiot1 DaneIdentyfikacyjne Nazwa], %w[Invoice AccountingSupplierParty Party PartyName Name] ]),
          "nip" => text_from_paths(doc, [ %w[Podmiot1 DaneIdentyfikacyjne NIP], %w[Invoice AccountingSupplierParty Party PartyTaxScheme CompanyID] ]),
          "address" => address_from_paths(doc, [ %w[Podmiot1 Adres], %w[Invoice AccountingSupplierParty Party PostalAddress] ])
        }.compact

        buyer = {
          "name" => text_from_paths(doc, [ %w[Podmiot2 DaneIdentyfikacyjne Nazwa], %w[Invoice AccountingCustomerParty Party PartyName Name] ]),
          "nip" => text_from_paths(doc, [ %w[Podmiot2 DaneIdentyfikacyjne NIP], %w[Invoice AccountingCustomerParty Party PartyTaxScheme CompanyID] ]),
          "address" => address_from_paths(doc, [ %w[Podmiot2 Adres], %w[Invoice AccountingCustomerParty Party PostalAddress] ])
        }.compact

        gross_amount_node = node_from_paths(doc, [ %w[Invoice LegalMonetaryTotal TaxInclusiveAmount], %w[Fa P_15] ])
        fa = node_from_paths(doc, [ %w[Fa] ])
        net_amount = sum_fa_fields(fa, FA_NET_FIELDS) ||
          text_from_paths(doc, [ %w[Invoice LegalMonetaryTotal TaxExclusiveAmount] ])
        vat_amount = sum_fa_fields(fa, FA_VAT_FIELDS) ||
          text_from_paths(doc, [ %w[Invoice TaxTotal TaxAmount] ])

        data = {
          "ksefNumber" => @ksef_number,
          "invoiceNumber" => text_from_paths(doc, [ %w[Fa P_2], %w[Invoice ID] ]),
          "invoiceType" => text_from_paths(doc, [ %w[Fa RodzajFaktury], %w[Invoice InvoiceTypeCode] ]),
          "issueDate" => text_from_paths(doc, [ %w[Fa P_1], %w[Invoice IssueDate] ]),
          "invoicingDate" => text_from_paths(doc, [ %w[Fa P_6], %w[Invoice TaxPointDate] ]),
          "paymentDueDate" => text_from_paths(doc, [
            %w[Fa Platnosc TerminPlatnosci Termin], %w[Fa TerminPlatnosci], %w[Fa P_18A],
            %w[Invoice DueDate], %w[Invoice PaymentMeans PaymentDueDate]
          ]),
          "paymentMethod" => text_from_paths(doc, [
            %w[Fa Platnosc FormaPlatnosci], %w[Fa Platnosc OpisPlatnosci],
            %w[Fa FormaPlatnosci], %w[Fa P_18B], %w[Invoice PaymentMeans PaymentMeansCode]
          ]),
          "netAmount" => net_amount,
          "grossAmount" => text_for_node(gross_amount_node),
          "vatAmount" => vat_amount,
          "currency" => text_from_paths(doc, [ %w[Fa KodWaluty] ]) || currency_from_nodes(gross_amount_node),
          "seller" => seller,
          "buyer" => buyer,
          "items" => items,
          "xml" => xml
        }.compact
        data.merge!(fa_details(doc.root, fa)) if fa
        data
      end

      private

      # Use direct children so repeated groups stay together, including in prefixed FA files.
      def children(node, name)
        return [] unless node

        node.elements.select { |element| element.name == name }
      end

      def child(node, name)
        node&.elements&.find { |element| element.name == name }
      end

      def field(node, name)
        text_for_node(child(node, name))
      end

      def records(node, name, fields)
        children(node, name).filter_map do |entry|
          values = fields.transform_values { |key| field(entry, key) }.compact
          values unless values.empty?
        end
      end

      def fa_details(root, fa)
        payment = child(fa, "Platnosc")
        terms = child(fa, "WarunkiTransakcji")
        period = child(fa, "OkresFa")
        {
          "saleDate" => field(fa, "P_6"),
          "periodFrom" => field(period, "P_6_Od"),
          "periodTo" => field(period, "P_6_Do"),
          "issuePlace" => field(fa, "P_1M"),
          "customerNumber" => field(child(root, "Podmiot2"), "NrKlienta"),
          "sellerContacts" => records(child(root, "Podmiot1"), "DaneKontaktowe", "email" => "Email", "phone" => "Telefon"),
          "paid" => field(payment, "Zaplacono"),
          "partialPayment" => field(payment, "ZnacznikZaplatyCzesciowej"),
          "paymentDate" => field(payment, "DataZaplaty"),
          "paymentCode" => field(payment, "FormaPlatnosci"),
          "deadlines" => children(payment, "TerminPlatnosci").filter_map { |entry| field(entry, "Termin") },
          "bankAccounts" => records(payment, "RachunekBankowy",
            "number" => "NrRB", "bank" => "NazwaBanku", "swift" => "SWIFT", "description" => "OpisRachunku"),
          "correctionReason" => field(fa, "PrzyczynaKorekty"),
          "originals" => records(fa, "DaneFaKorygowanej",
            "number" => "NrFaKorygowanej", "date" => "DataWystFaKorygowanej", "ksefNumber" => "NrKSeFFaKorygowanej"),
          "notes" => records(fa, "DodatkowyOpis", "key" => "Klucz", "value" => "Wartosc", "position" => "NrWiersza"),
          "orders" => records(terms, "Zamowienia", "number" => "NrZamowienia", "date" => "DataZamowienia"),
          "contracts" => records(terms, "Umowy", "number" => "NrUmowy", "date" => "DataUmowy"),
          "dispatchNotes" => children(fa, "WZ").filter_map { |node| text_for_node(node) },
          "thirdParties" => children(root, "Podmiot3").map { |party| third_party(party) }.reject(&:empty?),
          "footers" => children(child(root, "Stopka"), "Informacje").flat_map do |info|
            children(info, "StopkaFaktury").filter_map { |node| text_for_node(node) }
          end
        }.reject { |_, value| value.nil? || value == [] }
      end

      def third_party(party)
        identity = child(party, "DaneIdentyfikacyjne")
        {
          "name" => field(identity, "Nazwa"),
          "nip" => field(identity, "NIP"),
          "role" => field(party, "Rola"),
          "roleDescription" => field(party, "OpisRoli"),
          "address" => format_address(child(party, "Adres"))
        }.compact
      end

      def parse_document(xml)
        REXML::Document.new(xml.to_s)
      rescue REXML::ParseException => e
        raise Ksef::InvoiceError, "Invalid invoice XML: #{e.message}"
      end

      def text_from_paths(doc, paths)
        node = node_from_paths(doc, paths)
        text_for_node(node)
      end

      def text_for_node(node)
        return nil unless node

        value = node.text.to_s.strip
        value.empty? ? nil : value
      end

      def currency_from_nodes(*nodes)
        nodes.each do |node|
          next unless node

          currency = node.attributes["currencyID"].to_s.strip
          return currency unless currency.empty?
        end
        nil
      end

      def address_from_paths(doc, paths)
        address_node = node_from_paths(doc, paths)
        format_address(address_node)
      end

      def format_address(address_node)
        return nil unless address_node

        country = text_from_relative_paths(address_node, [ %w[KodKraju], %w[Country IdentificationCode], %w[IdentificationCode], %w[CountryCode] ])
        first_line = text_from_relative_paths(address_node, [ %w[AdresL1] ])
        second_line = text_from_relative_paths(address_node, [ %w[AdresL2] ])
        return [ first_line, second_line, country ].compact.join(", ") if first_line || second_line

        street = text_from_relative_paths(address_node, [ %w[Ulica], %w[StreetName] ])
        building_number = text_from_relative_paths(address_node, [ %w[NrDomu], %w[BuildingNumber] ])
        apartment_number = text_from_relative_paths(address_node, [ %w[NrLokalu] ])
        postal_code = text_from_relative_paths(address_node, [ %w[KodPocztowy], %w[PostalZone] ])
        city = text_from_relative_paths(address_node, [ %w[Miejscowosc], %w[CityName] ])
        post_office = text_from_relative_paths(address_node, [ %w[Poczta] ])
        municipality = text_from_relative_paths(address_node, [ %w[Gmina] ])
        county = text_from_relative_paths(address_node, [ %w[Powiat] ])
        province = text_from_relative_paths(address_node, [ %w[Wojewodztwo], %w[CountrySubentity] ])

        street_line = [ street, building_number ].compact.join(" ").strip
        unless apartment_number.to_s.strip.empty?
          street_line = street_line.empty? ? apartment_number : "#{street_line}/#{apartment_number}"
        end

        locality_line = [ postal_code, city ].compact.join(" ").strip
        region_line = [ municipality, county, province ].compact.join(", ").strip

        parts = [ street_line, locality_line, post_office, region_line, country ].reject { |value| value.to_s.strip.empty? }
        return nil if parts.empty?

        parts.join(", ")
      end

      def text_from_relative_paths(node, paths)
        paths.each do |path|
          matching_node = node_from_relative_paths(node, [ path ])
          value = text_for_node(matching_node)
          return value if value
        end

        nil
      end

      def node_from_relative_paths(node, paths)
        paths.each do |path|
          matching_node = find_node_by_local_path(node, path, [ local_name(node.name) ])
          return matching_node if matching_node
        end

        nil
      end

      def extract_items(doc)
        fa_rows = nodes_by_local_name(doc.root, "FaWiersz")
        items = if fa_rows.any?
          fa_rows.each_with_index.map { |row, index| map_fa_row_item(row, index + 1) }
        else
          ubl_rows = nodes_by_local_name(doc.root, "InvoiceLine")
          ubl_rows.map { |row| map_ubl_item(row) }
        end

        items.compact
      end

      def map_fa_row_item(row, fallback_position)
        item = {
          "lineId" => field(row, "UU_ID"),
          "beforeCorrection" => field(row, "StanPrzed"),
          "index" => field(row, "Indeks"),
          "grossUnitPrice" => field(row, "P_9B"),
          "position" => text_from_relative_paths(row, [ %w[NrWierszaFa], %w[LpFa] ]) || fallback_position.to_s,
          "description" => text_from_relative_paths(row, [ %w[P_7], %w[NazwaTowaruUslugi] ]),
          "quantity" => text_from_relative_paths(row, [ %w[P_8B], %w[Ilosc] ]),
          "unit" => text_from_relative_paths(row, [ %w[P_8A], %w[JednostkaMiary] ]),
          "unitPrice" => text_from_relative_paths(row, [ %w[P_9A], %w[CenaJednostkowaNetto], %w[CenaJednostkowa] ]),
          "netAmount" => text_from_relative_paths(row, [ %w[P_11], %w[WartoscNetto] ]),
          "vatRate" => text_from_relative_paths(row, [ %w[P_12], %w[StawkaPodatku] ]),
          "vatAmount" => text_from_relative_paths(row, [ %w[P_11Vat], %w[KwotaVat], %w[KwotaPodatku] ]),
          "grossAmount" => text_from_relative_paths(row, [ %w[P_11A], %w[WartoscBrutto] ])
        }.compact

        return nil unless item_has_content?(item)

        item
      end

      def map_ubl_item(row)
        quantity_node = node_from_relative_paths(row, [ %w[InvoicedQuantity] ])
        quantity = text_for_node(quantity_node)
        unit = quantity_node&.attributes&.[]("unitCode")&.to_s&.strip
        unit = nil if unit&.empty?

        unit_price_node = node_from_relative_paths(row, [ %w[Price PriceAmount] ])
        net_amount = text_from_relative_paths(row, [ %w[LineExtensionAmount] ])
        vat_amount = text_from_relative_paths(row, [ %w[TaxTotal TaxAmount] ])

        item = {
          "position" => text_from_relative_paths(row, [ %w[ID] ]),
          "description" => text_from_relative_paths(row, [ %w[Item Name] ]),
          "quantity" => quantity,
          "unit" => unit,
          "unitPrice" => text_for_node(unit_price_node),
          "netAmount" => net_amount,
          "vatRate" => text_from_relative_paths(row, [ %w[Item ClassifiedTaxCategory Percent] ]),
          "vatAmount" => vat_amount,
          "grossAmount" => sum_amounts(net_amount, vat_amount)
        }.compact

        return nil unless item_has_content?(item)

        item
      end

      def sum_amounts(first, second)
        first_decimal = decimal_value(first)
        second_decimal = decimal_value(second)
        return nil unless first_decimal && second_decimal

        format_decimal(first_decimal + second_decimal)
      end

      def item_has_content?(item)
        keys = %w[description quantity unit unitPrice grossUnitPrice netAmount vatRate vatAmount grossAmount]
        keys.any? { |key| !item[key].to_s.strip.empty? }
      end

      def nodes_by_local_name(root_node, target_name)
        matches = []
        each_node(root_node) do |node|
          matches << node if local_name(node.name) == target_name
        end
        matches
      end

      def sum_fa_fields(fa, fields)
        return unless fa

        amounts = fa.elements.filter_map do |node|
          decimal_value(node.text) if fields.include?(local_name(node.name))
        end
        format_decimal(amounts.sum) if amounts.any?
      end

      def decimal_value(text)
        normalized = text.to_s.strip.tr(",", ".")
        return nil if normalized.empty?

        amount = BigDecimal(normalized)
        amount if amount.finite?
      rescue ArgumentError
        nil
      end

      def format_decimal(decimal)
        whole, fraction = decimal.round(2).to_s("F").split(".")
        "#{whole}.#{fraction.ljust(2, '0')}"
      end

      def each_node(node, &block)
        yield node
        node.elements.each { |child| each_node(child, &block) }
      end

      def node_from_paths(doc, paths)
        paths.each do |path|
          node = find_node_by_local_path(doc.root, path, [ local_name(doc.root.name) ])
          return node if node
        end
        nil
      end

      def find_node_by_local_path(node, target_path, current_path)
        return node if current_path.last(target_path.length) == target_path

        node.elements.each do |child|
          child_path = current_path + [ local_name(child.name) ]
          match = find_node_by_local_path(child, target_path, child_path)
          return match if match
        end

        nil
      end

      def local_name(name)
        name.to_s.split(":").last
      end
    end
  end
end
