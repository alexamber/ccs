import AppKit

/// Lexical highlighting on the reader's bounded pages. One pass keeps keywords
/// inside a string or comment from overriding its color.
enum SourceHighlight {
    private static let families: [(String, String)] = [
        ("java kt kts scala groovy", "abstract assert boolean byte catch char class double enum extends final finally float implements import instanceof int interface long native new package private protected public record return short static strictfp super synchronized this throw throws transient try void volatile val var fun object data sealed when override"),
        ("go", "chan const defer fallthrough func go goto import interface map package range select struct type var string int error nil"),
        ("js jsx mjs cjs ts tsx mts cts", "as async await catch class const constructor debugger declare default delete enum export extends finally from function get implements import in infer instanceof interface keyof let module namespace new of private protected public readonly require return satisfies set static super this throw try type typeof undefined var void yield string boolean number unknown any"),
        ("py pyw pyi", "and as assert async await class def del elif except False finally from global import in is lambda None nonlocal not or pass raise True try with yield match"),
        ("sh bash zsh fish", "alias then fi elif done esac function in local declare readonly export source set echo printf exit test trap until unset shift"),
        ("swift", "actor as associatedtype async await catch class defer enum extension fileprivate func guard import in init inout internal is let nil open override private protocol public self static struct subscript throws throw try typealias var where weak some any"),
        ("c h cc cpp cxx hpp m mm cs", "auto bool char class const constexpr double enum extern float goto include inline int long namespace new private protected public short signed sizeof static struct template this throw try typedef union unsigned using virtual void volatile override string async await"),
        ("rs", "as async await crate dyn enum extern fn impl in let loop match mod move mut pub ref self Self static struct trait type unsafe use where"),
        ("rb php", "and begin class def do elsif end function in module new nil or private protected public require rescue unless yield"),
        ("sql", "select insert update delete from where group by order having join on inner left right as create table index drop values into limit distinct and or not is union"),
        ("css scss html htm xml vue svelte", "html head body div script style section span link class id href src color background display font margin padding")
    ]
    private static let keywords: [String: Set<String>] = {
        var result = [String: Set<String>]()
        for (extensions, words) in families {
            let tokens = Set((words + " if else for while do break continue return switch case default true false null").split(separator: " ").map(String.init))
            for ext in extensions.split(separator: " ") { result[String(ext)] = tokens }
        }
        return result
    }()
    static let extensions = Set(keywords.keys)
    private static let patterns: [String: NSRegularExpression] = {
        var patterns = [String: NSRegularExpression]()
        let comments = ["hash": #"#[^\r\n]*"#, "slash": #"//[^\r\n]*|/\*[\s\S]*?(?:\*/|\z)"#,
                        "sql": #"--[^\r\n]*|/\*[\s\S]*?(?:\*/|\z)"#, "markup": #"<!--[\s\S]*?(?:-->|\z)"#]
        for (key, comment) in comments {
            let pattern = "(" + comment + ")" + #"|("(?:\\.|[^"\\\r\n])*"|'(?:\\.|[^'\\\r\n])*'|\x60[^\x60]*\x60)|(\b(?:0x[\da-fA-F]+|\d+(?:\.\d+)?)\b)|([a-zA-Z_$][\w$]*)"#
            patterns[key] = try! NSRegularExpression(pattern: pattern)
        }
        return patterns
    }()
    static func apply(to result: NSMutableAttributedString, extension ext: String) {
        let kind: String
        switch ext {
        case "py", "pyw", "pyi", "rb", "sh", "bash", "zsh", "fish": kind = "hash"
        case "sql": kind = "sql"
        case "xml", "html", "htm", "svelte", "vue": kind = "markup"
        default: kind = "slash"
        }
        guard let words = keywords[ext], let pattern = patterns[kind] else { return }
        let text = result.string, source = text as NSString
        result.beginEditing()
        defer { result.endEditing() }
        pattern.enumerateMatches(in: text, range: NSRange(location: 0, length: result.length)) { match, _, _ in
            guard let match else { return }
            let color: NSColor
            if match.range(at: 1).location != NSNotFound { color = .secondaryLabelColor }
            else if match.range(at: 2).location != NSNotFound { color = .systemGreen }
            else if match.range(at: 3).location != NSNotFound { color = .systemOrange }
            else {
                let word = source.substring(with: match.range)
                if words.contains(ext == "sql" ? word.lowercased() : word) { color = .systemPurple }
                else if word.first?.isUppercase == true || word.first == "$" { color = .systemBlue }
                else if NSMaxRange(match.range) < source.length, source.character(at: NSMaxRange(match.range)) == 40 { color = .systemTeal }
                else { return }
            }
            result.addAttribute(.foregroundColor, value: color, range: match.range)
        }
    }
}
