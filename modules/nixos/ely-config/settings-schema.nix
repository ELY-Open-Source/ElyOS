# The JSON Schema of ely-settings.json (docs/elyd.md section 6), generated from the ely.* options: the ones a user can set, without internal and read-only ones and without those whose value JSON cannot hold. The build of a proposal checks the options themselves; this refuses what they cannot take before anything is built.
{ lib, options }:
let
  object = properties: required: {
    type = "object";
    additionalProperties = false;
    inherit properties required;
  };
  settable = option: !(option.internal or false) && !(option.readOnly or false);
  # The schemas of an option tree's settable options that have one, by name.
  properties =
    tree:
    lib.filterAttrs (_: schema: schema != null) (
      lib.mapAttrs (
        _: node:
        if !lib.isOption node then
          object (properties node) [ ]
        else if settable node then
          ofType node.type
        else
          null
      ) tree
    );
  submodule =
    type:
    let
      fields = removeAttrs (type.getSubOptions [ ]) [ "_module" ];
      schemas = properties fields;
      required = lib.attrNames (lib.filterAttrs (_: field: !(field ? default)) fields);
    in
    if lib.all (name: schemas ? ${name}) required then object schemas required else null;
  # `make` applied to the schema of the type's elements, null without one.
  ofElements =
    type: make:
    let
      schema = ofType type.nestedTypes.elemType;
    in
    if schema == null then null else make schema;
  # null for a type whose values JSON cannot hold.
  ofType =
    type:
    if lib.hasPrefix "strMatching " type.name then
      {
        type = "string";
        pattern = "^(?:${builtins.fromJSON (lib.removePrefix "strMatching " type.name)})$";
      }
    else
      {
        bool.type = "boolean";
        str.type = "string";
        nonEmptyStr = {
          type = "string";
          pattern = "[^ \\t\\n]";
        };
        path = {
          type = "string";
          pattern = "^/";
        };
        positiveInt = {
          type = "integer";
          minimum = 1;
        };
        numberBetween.type = "number";
        enum.enum = type.functor.payload.values;
        nullOr = ofElements type (schema: {
          anyOf = [
            { type = "null"; }
            schema
          ];
        });
        listOf = ofElements type (schema: {
          type = "array";
          items = schema;
        });
        attrsOf = ofElements type (schema: {
          type = "object";
          additionalProperties = schema;
        });
        submodule = submodule type;
        package = null;
      }
      .${type.name} or (throw "ely-settings.json has no schema for the option type ${type.name}");
in
object { ely = object (properties options) [ ]; } [ ]
