import Endpoints
import Foundation
import Testing

/// Form request bodies and `deepObject` query parameters.
@Suite struct FormsTests {
    private func send<E: Endpoint>(_ endpoint: E) throws -> (query: String?, body: String?, type: String?) {
        let request = try endpoint.urlRequest()
        return (
            request.url?.query?.removingPercentEncoding,
            request.httpBody.map { String(decoding: $0, as: UTF8.self).removingPercentEncoding ?? "" },
            request.value(forHTTPHeaderField: "Content-Type")
        )
    }

    @Test func queryParametersUseBrackets() throws {
        let range = Forms.ListCustomersEndpoint.ParameterComponents(
            created: .option1(.init(gte: 1, lt: 9)), expand: ["data.customer", "total"],
            metadata: ["b": "2", "a": "1"], limit: 3)
        let request = try send(Forms.ListCustomersEndpoint(parameterComponents: range))
        #expect(
            request.query
                == "created[gte]=1&created[lt]=9&expand[0]=data.customer&expand[1]=total"
                + "&metadata[a]=1&metadata[b]=2&limit=3")
        #expect(request.body == nil && request.type == nil)
        let exact = Forms.ListCustomersEndpoint.ParameterComponents(created: .option2(7))
        #expect(try send(Forms.ListCustomersEndpoint(parameterComponents: exact)).query == "created=7")
        #expect(try send(Forms.ListCustomersEndpoint()).query == nil)
    }

    @Test func nestedFieldsUseBrackets() throws {
        let body = Forms.CreateCustomerEndpoint.Body(
            name: "A & B", method: .card, starts: Date(timeIntervalSince1970: 0),
            address: .init(line1: "1 Main", postalCode: "00000"),
            items: [.init(price: 10, tags: ["x", "y"]), .init(price: 2.5)],
            metadata: .option1(["order": "1"]))
        let request = try send(Forms.CreateCustomerEndpoint(body: body))
        #expect(
            request.body
                == "address[line1]=1 Main&address[postal_code]=00000&items[0][price]=10&items[0][tags][0]=x"
                + "&items[0][tags][1]=y&items[1][price]=2.5&metadata[order]=1&method=card&name=A & B"
                + "&starts=1970-01-01T00:00:00.000Z")
        #expect(request.type == "application/x-www-form-urlencoded")
        // The empty string is how such an API clears a field.
        #expect(try send(Forms.CreateCustomerEndpoint(body: .init(metadata: .option2(.empty)))).body == "metadata=")
        #expect(try send(Forms.CreateCustomerEndpoint()).body == "")
    }

    @Test func fieldsWithoutAStyleRepeatArraysAndSendJSON() throws {
        let body = Forms.SendMessageEndpoint.Body(
            to: "+1", media: [URL(string: "https://a.example")!, URL(string: "https://b.example")!],
            filter: .init(kind: "sms"), details: .init(count: 2, at: Date(timeIntervalSince1970: 0)),
            extra: .array([.number(1), .string("two")]))
        #expect(
            try send(Forms.SendMessageEndpoint(body: body)).body
                == #"details={"at":"1970-01-01T00:00:00.000Z","count":2}&extra=1&extra=two&filter[kind]=sms"#
                + "&media=https://a.example&media=https://b.example&to=+1")
        #expect(try send(Forms.ReplaceLabelsEndpoint(body: ["b": "2", "a": "1"])).body == "a=1&b=2")
        #expect(try send(Forms.ReplaceLabelsEndpoint()).body == "")
    }
}
