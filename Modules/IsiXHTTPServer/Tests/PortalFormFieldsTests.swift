//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation
import Testing
@testable import IsiXHTTPServer

/// The pages a user customized before the portal asked for the proof of the
/// session get it in the forms the portal takes.
struct PortalFormFieldsTests {
    private let field = PortalFormFields.field

    @Test func aPostedFormWithoutTheFieldGetsItAsItsFirstChild() {
        for tag in [#"<form method="POST" action="/">"#, #"<form action="" method='post'>"#, "<FORM ACTION=/account METHOD=Post>",
                    #"<form id="form" method="post" onsubmit="return a > b;">"#, "<form\n\tmethod = \"post\"\n>",
                    #"<form action="%Info.baseUrl%/account" method="post">"#] {
            #expect(PortalFormFields.completing("<p>\(tag)<input name=\"a\"></form></p>") == "<p>\(tag)\(field)<input name=\"a\"></form></p>", "\(tag)")
        }
        // Each form is looked at on its own, also one that is never closed.
        #expect(PortalFormFields.completing(#"<form method="post"><form method="post"><input name="formToken"></form><form method="post">"#)
            == #"<form method="post">"# + field + #"<form method="post"><input name="formToken"></form><form method="post">"# + field)
    }

    @Test func aFormThatHasTheFieldStaysAsItIs() {
        for input in [#"<input type="hidden" name="formToken" value="%X:Info.formToken%" />"#, "<INPUT NAME='formToken'>", "<input name=formToken>"] {
            let page = "<form method=\"post\">\n<p>\(input)</p></form>"
            #expect(PortalFormFields.completing(page) == page)
        }
        let once = PortalFormFields.completing(#"<form method="post"></form>"#)
        #expect(PortalFormFields.completing(once) == once)
    }

    @Test func theFormOfANewAccountIsPosted() {
        let button = #"<button type="submit" name="action" value="new">Create New User</button></form>"#
        #expect(PortalFormFields.completing(#"<form method="GET" action="/admin/user">"# + button)
            == #"<form method="post" action="/admin/user">"# + field + button)
        #expect(PortalFormFields.completing(#"<form action="/admin/user">"# + button)
            == #"<form method="post" action="/admin/user">"# + field + button)
    }

    @Test func otherFormsDoNotLearnTheToken() {
        for page in [#"<form action="/studyList" method="get"><input name="search"></form>"#, #"<form action="/studyList"></form>"#,
                     #"<form data-method="post"></form>"#, #"<form onsubmit="method='post'" method="get"></form>"#,
                     // The file of an upload is the first part of its body.
                     #"<form id="form1" action="javascript:void(0);" method="post" enctype="multipart/form-data"></form>"#,
                     #"<form method="post" enctype="multipart/form-data"></form>"#,
                     #"<form method="post" action="https://elsewhere.test/"></form>"#, #"<form method="post" action="//elsewhere.test/"></form>"#,
                     // What a script writes is a string of its own.
                     #"<script>var a = "<form method='post'>";</script>"#, #"<!-- <form method="post"></form> -->"#] {
            #expect(PortalFormFields.completing(page) == page)
        }
    }

    @Test func theBundledPagesDoNotHaveItTwice() throws {
        let pages = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Horos/Resources/WebServicesHTML/English")
        let names = try FileManager.default.subpathsOfDirectory(atPath: pages.path).filter { $0.hasSuffix(".html") }
        #expect(names.contains("study.html") && names.contains("admin/index.html"))
        for name in names {
            let page = PortalFormFields.completing(try String(contentsOf: pages.appendingPathComponent(name), encoding: .utf8))
            for form in page.components(separatedBy: "<form").dropFirst() {
                let tag = form.prefix { $0 != ">" }.lowercased()
                let isCompleted = tag.contains(#"method="post""#) && !tag.contains("multipart/form-data")
                #expect(form.components(separatedBy: #"name="formToken""#).count - 1 == (isCompleted ? 1 : 0), "\(name): \(tag)")
            }
        }
    }
}
