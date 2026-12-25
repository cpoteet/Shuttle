// Copied from Clarc (https://github.com/ttnear/Clarc), Packages/Sources/ClarcCore/Utilities/SyntaxHighlighter.swift, Apache License 2.0. Changed: optional language, fixed font size, colors as constants, some light ones darker, AppKit variant dropped, merged runs, a cache.

import AppKit
import SwiftUI

// MARK: - Syntax Highlighter

enum SyntaxHighlighter {
    static func highlight(_ code: String, language: String?) -> AttributedString {
        let language = normalizeLanguage(language ?? "")
        let key = "\(language)\n\(code)" as NSString
        if let cached = cache.object(forKey: key) { return cached.value }
        let result = attributed(tokenize(code, language: language))
        cache.setObject(Highlighted(result), forKey: key, cost: code.utf8.count)
        return result
    }

    private final class Highlighted {
        let value: AttributedString
        init(_ value: AttributedString) { self.value = value }
    }

    private static let cache: NSCache<NSString, Highlighted> = {
        let cache = NSCache<NSString, Highlighted>()
        cache.totalCostLimit = 256 * 1024
        return cache
    }()

    /// One run for neighbors of the same kind, since every run costs the text layout.
    private static func attributed(_ tokens: [Token]) -> AttributedString {
        var result = AttributedString()
        var start = 0
        while start < tokens.count {
            let kind = tokens[start].kind
            var end = start
            var text = ""
            while end < tokens.count, tokens[end].kind == kind {
                text += tokens[end].text
                end += 1
            }
            result.append(AttributedString(text, attributes: attributes(of: kind)))
            start = end
        }
        return result
    }

    private static func attributes(of kind: TokenKind) -> AttributeContainer {
        var attributes = AttributeContainer()
        attributes.foregroundColor = color(for: kind)
        attributes.font = .system(size: TypeSize.code, weight: kind == .keyword || kind == .builtinType ? .medium : .regular,
                                  design: .monospaced)
        return attributes
    }

    static func normalizeLanguage(_ language: String) -> String {
        switch language.lowercased() {
        case "javascript": return "js"
        case "typescript": return "ts"
        case "python":     return "py"
        case "rust":       return "rs"
        case "ruby":       return "rb"
        case "shell", "bash", "zsh", "sh": return "sh"
        case "golang":     return "go"
        default:           return language.lowercased()
        }
    }

    // MARK: - Colors

    static let keywordColor = Color(light: .hex(0xA83389), dark: .hex(0xFF7AB2))
    static let stringColor = Color(light: .hex(0xB03A25), dark: .hex(0xFF8170))
    static let commentColor = Color(light: .hex(0x506B1C), dark: .hex(0x7EC856))
    static let numberColor = Color(light: .hex(0x1C00CF), dark: .hex(0xD0BF69))
    static let typeColor = Color(light: .hex(0x5B2699), dark: .hex(0xDABAFF))
    static let attributeColor = Color(light: .hex(0x7D5F00), dark: .hex(0xFFA14F))
    static let propertyColor = Color(light: .hex(0x3E6D74), dark: .hex(0x78C2B3))
    static let plainColor = Color(light: .hex(0x3C3929), dark: .hex(0xCCC9C0))

    static func color(for kind: TokenKind) -> Color {
        switch kind {
        case .keyword:     keywordColor
        case .string:      stringColor
        case .comment:     commentColor
        case .number:      numberColor
        case .builtinType: typeColor
        case .attribute:   attributeColor
        case .property:    propertyColor
        case .plain:       plainColor
        }
    }

    // MARK: - Tokenizer

    static func tokenize(_ code: String, language: String) -> [Token] {
        let lang = languageConfig(for: language)
        var tokens: [Token] = []
        let chars = Array(code)
        var i = 0

        while i < chars.count {
            if i + 1 < chars.count, chars[i] == "/" && chars[i + 1] == "*" {
                let start = i
                i += 2
                while i + 1 < chars.count, !(chars[i] == "*" && chars[i + 1] == "/") {
                    i += 1
                }
                if i + 1 < chars.count { i += 2 } else { i = chars.count }
                tokens.append(Token(text: String(chars[start..<i]), kind: .comment))
                continue
            }

            if let commentPrefix = lang.lineComment, chars[i...].starts(with: commentPrefix) {
                let start = i
                while i < chars.count, chars[i] != "\n" { i += 1 }
                tokens.append(Token(text: String(chars[start..<i]), kind: .comment))
                continue
            }

            if lang.hashComment, chars[i] == "#", (i == 0 || chars[i - 1] == "\n" || chars[i - 1] == " " || chars[i - 1] == "\t") {
                let start = i
                while i < chars.count, chars[i] != "\n" { i += 1 }
                tokens.append(Token(text: String(chars[start..<i]), kind: .comment))
                continue
            }

            if chars[i] == "\"" {
                if i + 2 < chars.count, chars[i + 1] == "\"", chars[i + 2] == "\"" {
                    let start = i
                    i += 3
                    while i + 2 < chars.count, !(chars[i] == "\"" && chars[i + 1] == "\"" && chars[i + 2] == "\"") {
                        if chars[i] == "\\" { i += 1 }
                        i += 1
                    }
                    if i + 2 < chars.count { i += 3 } else { i = chars.count }
                    tokens.append(Token(text: String(chars[start..<i]), kind: .string))
                    continue
                }

                let start = i
                i += 1
                while i < chars.count, chars[i] != "\"", chars[i] != "\n" {
                    i = min(i + (chars[i] == "\\" ? 2 : 1), chars.count)
                }
                if i < chars.count, chars[i] == "\"" { i += 1 }
                tokens.append(Token(text: String(chars[start..<i]), kind: .string))
                continue
            }

            if chars[i] == "'" {
                let start = i
                i += 1
                while i < chars.count, chars[i] != "'", chars[i] != "\n" {
                    i = min(i + (chars[i] == "\\" ? 2 : 1), chars.count)
                }
                if i < chars.count, chars[i] == "'" { i += 1 }
                tokens.append(Token(text: String(chars[start..<i]), kind: .string))
                continue
            }

            if chars[i] == "@" {
                let start = i
                i += 1
                while i < chars.count, chars[i].isLetter || chars[i].isNumber || chars[i] == "_" { i += 1 }
                if i > start + 1 {
                    tokens.append(Token(text: String(chars[start..<i]), kind: .attribute))
                    continue
                }
                tokens.append(Token(text: "@", kind: .plain))
                continue
            }

            if chars[i].isNumber || (chars[i] == "." && i + 1 < chars.count && chars[i + 1].isNumber) {
                let start = i
                if chars[i] == "0", i + 1 < chars.count, (chars[i + 1] == "x" || chars[i + 1] == "b" || chars[i + 1] == "o") {
                    i += 2
                    while i < chars.count, chars[i].isHexDigit || chars[i] == "_" { i += 1 }
                } else {
                    while i < chars.count, chars[i].isNumber || chars[i] == "." || chars[i] == "_" || chars[i] == "e" || chars[i] == "E" { i += 1 }
                }
                tokens.append(Token(text: String(chars[start..<i]), kind: .number))
                continue
            }

            if chars[i].isLetter || chars[i] == "_" {
                let start = i
                while i < chars.count, chars[i].isLetter || chars[i].isNumber || chars[i] == "_" { i += 1 }
                let word = String(chars[start..<i])
                if lang.keywords.contains(word) {
                    tokens.append(Token(text: word, kind: .keyword))
                } else if lang.types.contains(word) {
                    tokens.append(Token(text: word, kind: .builtinType))
                } else if word.first?.isUppercase == true {
                    tokens.append(Token(text: word, kind: .builtinType))
                } else {
                    if i < chars.count, chars[i] == "(" {
                        tokens.append(Token(text: word, kind: .property))
                    } else {
                        tokens.append(Token(text: word, kind: .plain))
                    }
                }
                continue
            }

            tokens.append(Token(text: String(chars[i]), kind: .plain))
            i += 1
        }

        return tokens
    }

    private static func languageConfig(for ext: String) -> LanguageConfig {
        switch ext {
        case "swift":
            return LanguageConfig(lineComment: "//", hashComment: false, keywords: swiftKeywords, types: swiftTypes)
        case "js", "jsx", "ts", "tsx":
            return LanguageConfig(lineComment: "//", hashComment: false, keywords: jsKeywords, types: jsTypes)
        case "py":
            return LanguageConfig(lineComment: nil, hashComment: true, keywords: pythonKeywords, types: pythonTypes)
        case "go":
            return LanguageConfig(lineComment: "//", hashComment: false, keywords: goKeywords, types: goTypes)
        case "rs":
            return LanguageConfig(lineComment: "//", hashComment: false, keywords: rustKeywords, types: rustTypes)
        case "rb":
            return LanguageConfig(lineComment: nil, hashComment: true, keywords: rubyKeywords, types: [])
        case "sh", "bash", "zsh":
            return LanguageConfig(lineComment: nil, hashComment: true, keywords: shellKeywords, types: [])
        case "css", "scss":
            return LanguageConfig(lineComment: "//", hashComment: false, keywords: cssKeywords, types: [])
        case "html", "xml":
            return LanguageConfig(lineComment: nil, hashComment: false, keywords: htmlKeywords, types: [])
        case "json":
            return LanguageConfig(lineComment: nil, hashComment: false, keywords: ["true", "false", "null"], types: [])
        case "yaml", "yml":
            return LanguageConfig(lineComment: nil, hashComment: true, keywords: ["true", "false", "null", "yes", "no"], types: [])
        case "sql":
            return LanguageConfig(lineComment: "--", hashComment: false, keywords: sqlKeywords, types: sqlTypes)
        default:
            return LanguageConfig(lineComment: "//", hashComment: true, keywords: [], types: [])
        }
    }

    // MARK: - Language Definitions

    private static let swiftKeywords: Set<String> = [
        "actor", "associatedtype", "async", "await", "break", "case", "catch", "class",
        "continue", "default", "defer", "deinit", "do", "else", "enum", "extension",
        "fallthrough", "fileprivate", "for", "func", "guard", "if", "import", "in",
        "init", "inout", "internal", "is", "let", "nonisolated", "open", "operator",
        "override", "precedencegroup", "private", "protocol", "public", "repeat",
        "rethrows", "return", "self", "some", "static", "struct", "subscript", "super",
        "switch", "throw", "throws", "try", "typealias", "var", "where", "while",
        "true", "false", "nil", "Self", "any", "consuming", "borrowing", "sending",
        "weak", "unowned", "lazy", "mutating", "nonmutating", "convenience", "required",
        "final", "dynamic", "indirect", "isolated",
    ]

    private static let swiftTypes: Set<String> = [
        "String", "Int", "Double", "Float", "Bool", "Array", "Dictionary", "Set",
        "Optional", "Result", "Error", "Void", "Any", "AnyObject", "Never",
        "CGFloat", "CGPoint", "CGSize", "CGRect", "URL", "Data", "Date",
        "View", "State", "Binding", "ObservedObject", "Published", "Environment",
        "ObservableObject", "Observable", "Identifiable", "Hashable", "Codable",
        "Equatable", "Comparable", "Sendable", "MainActor", "Task",
    ]

    private static let jsKeywords: Set<String> = [
        "async", "await", "break", "case", "catch", "class", "const", "continue",
        "debugger", "default", "delete", "do", "else", "export", "extends", "false",
        "finally", "for", "from", "function", "if", "import", "in", "instanceof",
        "let", "new", "null", "of", "return", "static", "super", "switch", "this",
        "throw", "true", "try", "typeof", "undefined", "var", "void", "while",
        "with", "yield", "type", "interface", "enum", "implements", "declare",
        "readonly", "abstract", "as", "keyof",
    ]

    private static let jsTypes: Set<String> = [
        "string", "number", "boolean", "object", "symbol", "bigint",
        "Promise", "Map", "Set", "Array", "Object", "Function",
        "Record", "Partial", "Required", "Readonly", "Pick", "Omit",
    ]

    private static let pythonKeywords: Set<String> = [
        "and", "as", "assert", "async", "await", "break", "class", "continue",
        "def", "del", "elif", "else", "except", "finally", "for", "from",
        "global", "if", "import", "in", "is", "lambda", "nonlocal", "not",
        "or", "pass", "raise", "return", "try", "while", "with", "yield",
        "True", "False", "None",
    ]

    private static let pythonTypes: Set<String> = [
        "int", "float", "str", "bool", "list", "dict", "set", "tuple",
        "bytes", "type", "object", "Exception",
    ]

    private static let goKeywords: Set<String> = [
        "break", "case", "chan", "const", "continue", "default", "defer",
        "else", "fallthrough", "for", "func", "go", "goto", "if", "import",
        "interface", "map", "package", "range", "return", "select", "struct",
        "switch", "type", "var", "true", "false", "nil",
    ]

    private static let goTypes: Set<String> = [
        "bool", "byte", "complex64", "complex128", "error", "float32", "float64",
        "int", "int8", "int16", "int32", "int64", "rune", "string",
        "uint", "uint8", "uint16", "uint32", "uint64", "uintptr",
    ]

    private static let rustKeywords: Set<String> = [
        "as", "async", "await", "break", "const", "continue", "crate", "dyn",
        "else", "enum", "extern", "false", "fn", "for", "if", "impl", "in",
        "let", "loop", "match", "mod", "move", "mut", "pub", "ref", "return",
        "self", "static", "struct", "super", "trait", "true", "type", "unsafe",
        "use", "where", "while",
    ]

    private static let rustTypes: Set<String> = [
        "bool", "char", "f32", "f64", "i8", "i16", "i32", "i64", "i128",
        "isize", "str", "u8", "u16", "u32", "u64", "u128", "usize",
        "String", "Vec", "Box", "Option", "Result", "HashMap", "HashSet",
    ]

    private static let rubyKeywords: Set<String> = [
        "begin", "break", "case", "class", "def", "do", "else", "elsif",
        "end", "ensure", "false", "for", "if", "in", "module", "next",
        "nil", "not", "or", "raise", "rescue", "return", "self", "super",
        "then", "true", "unless", "until", "when", "while", "yield",
        "require", "include", "extend", "attr_accessor", "attr_reader",
    ]

    private static let shellKeywords: Set<String> = [
        "if", "then", "else", "elif", "fi", "for", "while", "do", "done",
        "case", "esac", "in", "function", "return", "exit", "local",
        "export", "source", "echo", "read", "set", "unset", "true", "false",
    ]

    private static let cssKeywords: Set<String> = [
        "import", "media", "keyframes", "font-face", "supports", "charset",
        "important", "inherit", "initial", "unset", "none", "auto",
    ]

    private static let htmlKeywords: Set<String> = [
        "html", "head", "body", "div", "span", "p", "a", "img", "ul", "ol",
        "li", "h1", "h2", "h3", "h4", "h5", "h6", "table", "tr", "td",
        "th", "form", "input", "button", "select", "option", "textarea",
        "script", "style", "link", "meta", "title", "section", "article",
        "nav", "header", "footer", "main", "aside",
    ]

    private static let sqlKeywords: Set<String> = [
        "select", "from", "where", "and", "or", "not", "insert", "into",
        "values", "update", "set", "delete", "create", "table", "alter",
        "drop", "index", "join", "inner", "left", "right", "outer", "on",
        "group", "by", "order", "having", "limit", "offset", "as", "null",
        "is", "in", "between", "like", "exists", "case", "when", "then",
        "else", "end", "distinct", "union", "all", "primary", "key",
        "foreign", "references", "default", "constraint", "true", "false",
        "SELECT", "FROM", "WHERE", "AND", "OR", "NOT", "INSERT", "INTO",
        "VALUES", "UPDATE", "SET", "DELETE", "CREATE", "TABLE", "ALTER",
        "DROP", "INDEX", "JOIN", "INNER", "LEFT", "RIGHT", "OUTER", "ON",
        "GROUP", "BY", "ORDER", "HAVING", "LIMIT", "OFFSET", "AS", "NULL",
        "IS", "IN", "BETWEEN", "LIKE", "EXISTS", "CASE", "WHEN", "THEN",
        "ELSE", "END", "DISTINCT", "UNION", "ALL", "PRIMARY", "KEY",
        "FOREIGN", "REFERENCES", "DEFAULT", "CONSTRAINT", "TRUE", "FALSE",
    ]

    private static let sqlTypes: Set<String> = [
        "int", "integer", "varchar", "text", "boolean", "date", "timestamp",
        "float", "double", "decimal", "char", "blob", "serial", "bigint",
        "INT", "INTEGER", "VARCHAR", "TEXT", "BOOLEAN", "DATE", "TIMESTAMP",
        "FLOAT", "DOUBLE", "DECIMAL", "CHAR", "BLOB", "SERIAL", "BIGINT",
    ]
}

// MARK: - Token Types

struct Token {
    let text: String
    let kind: TokenKind
}

enum TokenKind {
    case keyword, string, comment, number, builtinType, attribute, property, plain
}

private struct LanguageConfig {
    let lineComment: String?
    let hashComment: Bool
    let keywords: Set<String>
    let types: Set<String>
}

// MARK: - Color Helpers

private extension Color {
    init(light: Color, dark: Color) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return isDark ? NSColor(dark) : NSColor(light)
        })
    }

    static func hex(_ hex: UInt) -> Color {
        Color(
            red: Double((hex >> 16) & 0xFF) / 255.0,
            green: Double((hex >> 8) & 0xFF) / 255.0,
            blue: Double(hex & 0xFF) / 255.0
        )
    }
}
