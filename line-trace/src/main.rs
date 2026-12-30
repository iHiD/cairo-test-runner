//! Writes a traced copy of a Cairo file for Worlds.
//!
//! Usage: worlds_lines [--skip-lines 4,7] main.cairo > traced.cairo
//!
//! The copy calls `crate::worlds_trace` before each statement, after each change to a
//! local variable, and when a function starts and returns. Every call goes inside an
//! existing line, so the compiler and the tracer name the same lines as the original.
//! Calls that report values are left off the lines given to `--skip-lines`, which is how
//! the build retries a copy that failed to compile.
//! Each `println!` and `print!` becomes a call that sends the text with its line.

use std::collections::BTreeSet;
use std::process::ExitCode;

use cairo_lang_parser::utils::SimpleParserDatabase;
use cairo_lang_syntax::node::kind::SyntaxKind;
use cairo_lang_syntax::node::{SyntaxNode, TypedSyntaxNode, ast};
use salsa::Database;

const TRACE: &str = "crate::worlds_trace";

struct Insertion {
    offset: usize,
    // How many bytes of the source the text takes the place of.
    replaces: usize,
    order: usize,
    text: String,
}

struct Function {
    id: usize,
    locals: BTreeSet<String>,
}

struct Rewriter<'a> {
    db: &'a dyn Database,
    source: &'a str,
    line_starts: Vec<usize>,
    skip: BTreeSet<usize>,
    insertions: Vec<Insertion>,
    functions: usize,
}

impl<'a> Rewriter<'a> {
    fn line_of(&self, offset: usize) -> usize {
        match self.line_starts.binary_search(&offset) {
            Ok(index) => index + 1,
            Err(index) => index,
        }
    }

    fn start(&self, node: SyntaxNode<'a>) -> usize {
        node.span_without_trivia(self.db).start.as_u32() as usize
    }

    fn end(&self, node: SyntaxNode<'a>) -> usize {
        node.span_without_trivia(self.db).end.as_u32() as usize
    }

    fn text(&self, node: SyntaxNode<'a>) -> &'a str {
        let span = node.span_without_trivia(self.db);
        &self.source[span.start.as_u32() as usize..span.end.as_u32() as usize]
    }

    fn insert(&mut self, offset: usize, text: String) {
        self.replace(offset, 0, text);
    }

    fn replace(&mut self, offset: usize, replaces: usize, text: String) {
        let order = self.insertions.len();
        self.insertions.push(Insertion { offset, replaces, order, text });
    }

    // `println!("{}", x)` on line 7 becomes `print(7, true, format!("{}", x))`.
    fn print(&mut self, node: SyntaxNode<'a>) {
        let db = self.db;
        let call = ast::ExprInlineMacro::from_syntax_node(db, node);
        let new_line = match self.text(call.path(db).as_syntax_node()) {
            "println" => "true",
            "print" => "false",
            _ => return,
        };
        let start = self.start(node);
        let line = self.line_of(start);
        let arguments = call.arguments(db).as_syntax_node();
        let inside = self.text(arguments);
        if inside.len() <= 2 || inside[1..inside.len() - 1].trim().is_empty() {
            self.replace(start, self.end(node) - start, format!("{TRACE}::print({line}, {new_line}, \"\")"));
            return;
        }
        let bang = self.end(call.bang(db).as_syntax_node());
        self.replace(start, bang - start, format!("{TRACE}::print({line}, {new_line}, format!"));
        self.insert(self.end(node), ")".to_string());
    }

    // Calls that report values can fail to compile, for example on a moved value,
    // so they are left off the lines named by --skip-lines.
    fn insert_value_call(&mut self, offset: usize, text: String) {
        if !self.skip.contains(&self.line_of(offset)) {
            self.insert(offset, text);
        }
    }

    fn visit(&mut self, node: SyntaxNode<'a>, function: Option<&mut Function>) {
        match node.kind(self.db) {
            SyntaxKind::FunctionWithBody => {
                self.function(ast::FunctionWithBody::from_syntax_node(self.db, node));
                return;
            }
            SyntaxKind::ExprInlineMacro => {
                if function.is_some() {
                    self.print(node);
                }
                return;
            }
            // A closure can run from inside another function, so its lines would land in the wrong frame.
            SyntaxKind::ExprClosure | SyntaxKind::ItemInlineMacro => return,
            _ => {}
        }
        let Some(function) = function else {
            for child in node.get_children(self.db).iter() {
                self.visit(*child, None);
            }
            return;
        };
        match node.kind(self.db) {
            SyntaxKind::StatementList => self.statements(node, function),
            SyntaxKind::ExprWhile | SyntaxKind::ExprLoop | SyntaxKind::ExprFor => {
                self.looping(node, function)
            }
            SyntaxKind::StatementReturn => {
                self.returning(ast::StatementReturn::from_syntax_node(self.db, node), function)
            }
            _ => {}
        }
        for child in node.get_children(self.db).iter() {
            self.visit(*child, Some(function));
        }
    }

    fn function(&mut self, item: ast::FunctionWithBody<'a>) {
        let db = self.db;
        let declaration = item.declaration(db);
        let signature = declaration.signature(db);
        let is_const = matches!(declaration.optional_const(db), ast::OptionTerminalConst::TerminalConst(_));
        let is_nopanic = matches!(signature.optional_no_panic(db), ast::OptionTerminalNoPanic::TerminalNoPanic(_));
        if is_const || is_nopanic {
            // Printing may panic, so a nopanic function can't be traced.
            return;
        }

        self.functions += 1;
        let mut function = Function { id: self.functions, locals: BTreeSet::new() };
        let name = self.text(declaration.name(db).as_syntax_node());
        let line = self.line_of(self.start(declaration.name(db).as_syntax_node()));
        let body = item.body(db);
        let open = self.end(body.lbrace(db).as_syntax_node());

        let mut entry = format!("{TRACE}::enter({}, \"{name}\", {line}); ", function.id);
        for param in signature.parameters(db).elements(db) {
            let param_name = self.text(param.name(db).as_syntax_node()).to_string();
            if param_name == "self" || param_name.starts_with('_') {
                continue;
            }
            if !self.skip.contains(&line) {
                entry.push_str(&format!("{TRACE}::changed({line}, \"{param_name}\", @{param_name}); "));
            }
            function.locals.insert(param_name);
        }
        self.insert(open, entry);

        self.visit(body.statements(db).as_syntax_node(), Some(&mut function));

        // The function returns by its last expression, or by reaching its closing brace.
        let statements: Vec<_> = body.statements(db).elements(db).collect();
        let tail = match statements.last() {
            Some(ast::Statement::Expr(statement))
                if matches!(statement.semicolon(db), ast::OptionTerminalSemicolon::Empty(_)) =>
            {
                Some(statement.expr(db).as_syntax_node())
            }
            _ => None,
        };
        // A call after a loop that never ends, or after a `return`, would never run, and the
        // compiler would warn about it. Any warning makes the build check the code as written too.
        let ends = match statements.last() {
            Some(ast::Statement::Expr(statement)) => self.never_ends(statement.expr(db).as_syntax_node()),
            Some(ast::Statement::Return(_)) => true,
            _ => false,
        };
        match tail {
            _ if ends => {}
            Some(expr) => self.wrap_return(expr, &function),
            None => {
                let close = self.start(body.rbrace(db).as_syntax_node());
                self.insert(close, format!("{TRACE}::leave({}); ", function.id));
            }
        }
    }

    // A `loop` with no `break` of its own never ends.
    fn never_ends(&self, expr: SyntaxNode<'a>) -> bool {
        expr.kind(self.db) == SyntaxKind::ExprLoop && !self.breaks(expr)
    }

    fn breaks(&self, node: SyntaxNode<'a>) -> bool {
        node.get_children(self.db).iter().any(|child| match child.kind(self.db) {
            SyntaxKind::StatementBreak => true,
            SyntaxKind::ExprLoop | SyntaxKind::ExprWhile | SyntaxKind::ExprFor | SyntaxKind::ExprClosure => false,
            _ => self.breaks(*child),
        })
    }

    // `expr` becomes `{ let __worlds_r = expr; leave(); __worlds_r }`, on the same lines.
    fn wrap_return(&mut self, expr: SyntaxNode<'a>, function: &Function) {
        let (start, end) = (self.start(expr), self.end(expr));
        if self.skip.contains(&self.line_of(end)) {
            return;
        }
        self.insert(start, "{ let __worlds_r = ".to_string());
        self.insert(end, format!("; {TRACE}::leave({}); __worlds_r }}", function.id));
    }

    fn returning(&mut self, statement: ast::StatementReturn<'a>, function: &mut Function) {
        let db = self.db;
        match statement.expr_clause(db) {
            ast::OptionExprClause::ExprClause(clause) => {
                self.wrap_return(clause.expr(db).as_syntax_node(), function)
            }
            ast::OptionExprClause::Empty(_) => {
                let start = self.start(statement.return_kw(db).as_syntax_node());
                self.insert(start, format!("{TRACE}::leave({}); ", function.id));
            }
        }
    }

    // A loop sends its own line each time it goes round, and a `for` loop sends its variables.
    fn looping(&mut self, node: SyntaxNode<'a>, function: &mut Function) {
        let db = self.db;
        let line = self.line_of(self.start(node));
        let (body, pattern) = match node.kind(db) {
            SyntaxKind::ExprWhile => (ast::ExprWhile::from_syntax_node(db, node).body(db), None),
            SyntaxKind::ExprLoop => (ast::ExprLoop::from_syntax_node(db, node).body(db), None),
            _ => {
                let expr = ast::ExprFor::from_syntax_node(db, node);
                (expr.body(db), Some(expr.pattern(db).as_syntax_node()))
            }
        };
        let open = self.end(body.lbrace(db).as_syntax_node());
        let mut text = format!("{TRACE}::line({line}, {}); ", function.id);
        if let Some(pattern) = pattern {
            for name in self.bound_names(pattern) {
                if !self.skip.contains(&line) {
                    text.push_str(&format!("{TRACE}::changed({line}, \"{name}\", @{name}); "));
                }
                function.locals.insert(name);
            }
        }
        self.insert(open, text);
    }

    fn statements(&mut self, list: SyntaxNode<'a>, function: &mut Function) {
        let db = self.db;
        let list = ast::StatementList::from_syntax_node(db, list);
        for statement in list.elements(db) {
            let node = statement.as_syntax_node();
            let start = self.start(node);
            let line = self.line_of(start);
            match &statement {
                ast::Statement::Item(_) | ast::Statement::Missing(_) => continue,
                _ => {}
            }
            self.insert(start, format!("{TRACE}::line({line}, {}); ", function.id));

            match statement {
                ast::Statement::Let(statement) => {
                    let after = self.end(statement.semicolon(db).as_syntax_node());
                    for name in self.bound_names(statement.pattern(db).as_syntax_node()) {
                        self.insert_value_call(
                            after,
                            format!(" {TRACE}::changed({line}, \"{name}\", @{name});"),
                        );
                        function.locals.insert(name);
                    }
                }
                ast::Statement::Expr(statement) => {
                    let expr = statement.expr(db);
                    let semicolon = match statement.semicolon(db) {
                        ast::OptionTerminalSemicolon::TerminalSemicolon(semicolon) => {
                            Some(self.end(semicolon.as_syntax_node()))
                        }
                        ast::OptionTerminalSemicolon::Empty(_) => None,
                    };
                    self.expression_statement(expr, semicolon, line, function);
                }
                _ => {}
            }
        }
    }

    fn expression_statement(
        &mut self,
        expr: ast::Expr<'a>,
        semicolon: Option<usize>,
        line: usize,
        function: &Function,
    ) {
        let db = self.db;
        if let ast::Expr::Binary(binary) = &expr {
            let op = binary.op(db).as_syntax_node().kind(db);
            let assigns = matches!(
                op,
                SyntaxKind::TerminalEq
                    | SyntaxKind::TerminalPlusEq
                    | SyntaxKind::TerminalMinusEq
                    | SyntaxKind::TerminalMulEq
                    | SyntaxKind::TerminalDivEq
                    | SyntaxKind::TerminalModEq
            );
            if assigns {
                if let Some(name) = self.root_name(binary.lhs(db).as_syntax_node()) {
                    // An assignment gives no value, so one at the end of a block can take a semicolon.
                    let (after, lead) = match semicolon {
                        Some(after) => (after, " "),
                        None => (self.end(expr.as_syntax_node()), "; "),
                    };
                    self.insert_value_call(
                        after,
                        format!("{lead}{TRACE}::changed({line}, \"{name}\", @{name});"),
                    );
                }
                return;
            }
        }

        // A method call or a `ref` argument can change a variable. The tracer sends it if it did.
        let Some(after) = semicolon else { return };
        let mut names = BTreeSet::new();
        if let ast::Expr::Binary(binary) = &expr {
            if binary.op(db).as_syntax_node().kind(db) == SyntaxKind::TerminalDot {
                if let Some(name) = self.root_name(binary.lhs(db).as_syntax_node()) {
                    names.insert(name);
                }
            }
        }
        self.ref_arguments(expr.as_syntax_node(), &mut names);
        for name in names {
            if function.locals.contains(&name) {
                self.insert_value_call(
                    after,
                    format!(" {TRACE}::touched({line}, \"{name}\", @{name});"),
                );
            }
        }
    }

    fn ref_arguments(&self, node: SyntaxNode<'a>, names: &mut BTreeSet<String>) {
        let db = self.db;
        match node.kind(db) {
            SyntaxKind::ExprClosure | SyntaxKind::ExprBlock => return,
            SyntaxKind::Arg => {
                let arg = ast::Arg::from_syntax_node(db, node);
                let is_ref = arg
                    .modifiers(db)
                    .elements(db)
                    .any(|modifier| matches!(modifier, ast::Modifier::Ref(_)));
                if is_ref {
                    if let ast::ArgClause::Unnamed(clause) = arg.arg_clause(db) {
                        if let Some(name) = self.root_name(clause.value(db).as_syntax_node()) {
                            names.insert(name);
                        }
                    }
                }
            }
            _ => {}
        }
        for child in node.get_children(db).iter() {
            self.ref_arguments(*child, names);
        }
    }

    // The variable at the root of `x`, `x.field` or `x.field.other`.
    fn root_name(&self, node: SyntaxNode<'a>) -> Option<String> {
        let db = self.db;
        match node.kind(db) {
            SyntaxKind::ExprPath => {
                let text = self.text(node);
                let is_name = !text.is_empty()
                    && text.chars().all(|c| c.is_ascii_alphanumeric() || c == '_')
                    && !text.starts_with(|c: char| c.is_ascii_digit() || c == '_')
                    && text != "self";
                is_name.then(|| text.to_string())
            }
            SyntaxKind::ExprBinary => {
                let binary = ast::ExprBinary::from_syntax_node(db, node);
                if binary.op(db).as_syntax_node().kind(db) == SyntaxKind::TerminalDot {
                    self.root_name(binary.lhs(db).as_syntax_node())
                } else {
                    None
                }
            }
            _ => None,
        }
    }

    // A name with no `mut` parses as a path, so a pattern's names are its identifiers and its one-word paths.
    // A path that starts with a capital letter is an enum's variant, such as `None`.
    fn bound_names(&self, pattern: SyntaxNode<'a>) -> Vec<String> {
        let db = self.db;
        let mut names: Vec<String> = Vec::new();
        for node in std::iter::once(pattern).chain(pattern.descendants(db)) {
            let name = match node.kind(db) {
                SyntaxKind::PatternIdentifier => {
                    self.text(ast::PatternIdentifier::from_syntax_node(db, node).name(db).as_syntax_node())
                }
                SyntaxKind::ExprPath => self.text(node),
                _ => continue,
            };
            let is_name = name.starts_with(|c: char| c.is_ascii_lowercase())
                && name.chars().all(|c| c.is_ascii_alphanumeric() || c == '_');
            if is_name && !names.iter().any(|known| known == name) {
                names.push(name.to_string());
            }
        }
        names
    }
}

fn main() -> ExitCode {
    let mut args = std::env::args().skip(1);
    let mut skip = BTreeSet::new();
    let mut path = None;
    while let Some(arg) = args.next() {
        if arg == "--skip-lines" {
            for line in args.next().unwrap_or_default().split(',') {
                if let Ok(line) = line.trim().parse() {
                    skip.insert(line);
                }
            }
        } else {
            path = Some(arg);
        }
    }
    let Some(path) = path else {
        eprintln!("usage: worlds_lines [--skip-lines 4,7] main.cairo");
        return ExitCode::from(2);
    };
    let source = match std::fs::read_to_string(&path) {
        Ok(source) => source,
        Err(error) => {
            eprintln!("worlds_lines: can't read {path}: {error}");
            return ExitCode::from(2);
        }
    };

    let db = SimpleParserDatabase::default();
    let root = match db.parse_virtual(source.clone()) {
        Ok(root) => root,
        Err(_) => {
            // The compiler reports the student's syntax errors from the plain build.
            eprintln!("worlds_lines: {path} doesn't parse");
            return ExitCode::from(1);
        }
    };

    let mut line_starts = vec![0];
    for (index, byte) in source.bytes().enumerate() {
        if byte == b'\n' {
            line_starts.push(index + 1);
        }
    }
    let mut rewriter = Rewriter {
        db: &db,
        source: &source,
        line_starts,
        skip,
        insertions: Vec::new(),
        functions: 0,
    };
    rewriter.visit(root, None);

    let mut insertions = rewriter.insertions;
    insertions.sort_by_key(|insertion| (insertion.offset, insertion.order));
    let mut output = String::with_capacity(source.len() * 2);
    let mut at = 0;
    for insertion in insertions {
        output.push_str(&source[at..insertion.offset]);
        output.push_str(&insertion.text);
        at = insertion.offset + insertion.replaces;
    }
    output.push_str(&source[at..]);
    print!("{output}");
    ExitCode::SUCCESS
}
