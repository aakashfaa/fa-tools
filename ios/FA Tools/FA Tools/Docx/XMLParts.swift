//
//  XMLParts.swift
//  FA Tools
//
//  Static/wrapper OOXML package parts: content types, relationship files,
//  namespace-declaring root wrappers, minimal styles/settings, doc properties.
//

import Foundation

enum XMLParts {
    private static let xmlDeclaration = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"

    /// Every namespace prefix used anywhere in document.xml / header*.xml content.
    private static let wordNamespaces = """
    xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" \
    xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" \
    xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" \
    xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" \
    xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture" \
    xmlns:w14="http://schemas.microsoft.com/office/word/2010/wordml"
    """

    static func document(bodyXML: String) -> String {
        "\(xmlDeclaration)<w:document \(wordNamespaces)><w:body>\(bodyXML)</w:body></w:document>"
    }

    static func headerWrapper(bodyXML: String) -> String {
        "\(xmlDeclaration)<w:hdr \(wordNamespaces)>\(bodyXML)</w:hdr>"
    }

    static func documentRels(imageEmbeds: [DocxImageRelationships.Embed]) -> String {
        var rels = """
        <Relationship Id="rIdHeader1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/header" Target="header1.xml"/>
        <Relationship Id="rIdHeader2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/header" Target="header2.xml"/>
        <Relationship Id="rIdStyles" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
        <Relationship Id="rIdSettings" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/settings" Target="settings.xml"/>
        """
        for embed in imageEmbeds {
            rels += "<Relationship Id=\"\(embed.relID)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/image\" Target=\"media/\(embed.mediaFileName)\"/>"
        }
        return relationshipsWrapper(rels)
    }

    static func headerRels(imageEmbeds: [DocxImageRelationships.Embed]) -> String {
        var rels = ""
        for embed in imageEmbeds {
            rels += "<Relationship Id=\"\(embed.relID)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/image\" Target=\"media/\(embed.mediaFileName)\"/>"
        }
        return relationshipsWrapper(rels)
    }

    static var rootRels: String {
        relationshipsWrapper("""
        <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
        <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties" Target="docProps/core.xml"/>
        <Relationship Id="rId3" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/extended-properties" Target="docProps/app.xml"/>
        """)
    }

    private static func relationshipsWrapper(_ relationshipsXML: String) -> String {
        "\(xmlDeclaration)<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">\(relationshipsXML)</Relationships>"
    }

    static var contentTypes: String {
        """
        \(xmlDeclaration)<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">\
        <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>\
        <Default Extension="xml" ContentType="application/xml"/>\
        <Default Extension="png" ContentType="image/png"/>\
        <Default Extension="jpg" ContentType="image/jpeg"/>\
        <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>\
        <Override PartName="/word/header1.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.header+xml"/>\
        <Override PartName="/word/header2.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.header+xml"/>\
        <Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>\
        <Override PartName="/word/settings.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.settings+xml"/>\
        <Override PartName="/docProps/core.xml" ContentType="application/vnd.openxmlformats-package.core-properties+xml"/>\
        <Override PartName="/docProps/app.xml" ContentType="application/vnd.openxmlformats-officedocument.extended-properties+xml"/>\
        </Types>
        """
    }

    static var docPropsCore: String {
        """
        \(xmlDeclaration)<cp:coreProperties \
        xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" \
        xmlns:dc="http://purl.org/dc/elements/1.1/" \
        xmlns:dcterms="http://purl.org/dc/terms/" \
        xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">\
        <dc:title>Field Report</dc:title>\
        <dc:creator>FA Tools</dc:creator>\
        <cp:lastModifiedBy>FA Tools</cp:lastModifiedBy>\
        </cp:coreProperties>
        """
    }

    static var docPropsApp: String {
        """
        \(xmlDeclaration)<Properties xmlns="http://schemas.openxmlformats.org/officeDocument/2006/extended-properties">\
        <Application>FA Tools</Application>\
        </Properties>
        """
    }

    static var styles: String {
        """
        \(xmlDeclaration)<w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">\
        <w:docDefaults>\
        <w:rPrDefault><w:rPr><w:rFonts w:ascii="Arial" w:hAnsi="Arial" w:cs="Arial"/>\
        <w:sz w:val="18"/><w:szCs w:val="18"/></w:rPr></w:rPrDefault>\
        </w:docDefaults>\
        <w:style w:type="paragraph" w:default="1" w:styleId="Normal">\
        <w:name w:val="Normal"/><w:qFormat/>\
        </w:style>\
        </w:styles>
        """
    }

    static var settings: String {
        """
        \(xmlDeclaration)<w:settings xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">\
        <w:defaultTabStop w:val="720"/>\
        </w:settings>
        """
    }
}
