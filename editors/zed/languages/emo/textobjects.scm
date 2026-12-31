(def_declaration
  body: (block) @function.inside) @function.around

(struct_declaration) @struct.around

(enum_declaration) @struct.around

(interface_declaration) @struct.around

(comment)+ @comment.around
