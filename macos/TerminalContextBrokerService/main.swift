import Foundation

let delegate = TerminalContextBrokerServiceDelegate()
let listener = NSXPCListener.service()
listener.delegate = delegate
listener.resume()
