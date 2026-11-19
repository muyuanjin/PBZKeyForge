using System;
using System.Collections;
using System.Collections.Generic;
using System.Linq;
using System.Reflection;

namespace PBZKeyForge
{
    public sealed partial class KeyEnhancementConfiguration
    {
        static readonly Dictionary<Type, FieldInfo[]> ContentFields = new[] {
            typeof(KeyEnhancementConfiguration), typeof(KeyEnhancementScheme), typeof(KeyEnhancementRule),
            typeof(KeyEnhancementOutput), typeof(KeyEnhancementSuppression), typeof(NativeBindingOverride)
        }.ToDictionary(type => type, type => type.GetFields(BindingFlags.Instance | BindingFlags.Public));

        internal bool DeploymentEquals(KeyEnhancementConfiguration other)
        { return SameContent(DeploymentContent(), other.DeploymentContent()); }

        internal bool ContentEquals(KeyEnhancementConfiguration other)
        {
            StoreSelectedScheme(); other.StoreSelectedScheme();
            return SameContent(this, other);
        }

        internal bool SharedSchemeEquals(KeyEnhancementConfiguration other)
        {
            StoreSelectedScheme(); other.StoreSelectedScheme();
            return Enabled == other.Enabled && SameContent(RuntimeHotkeys, other.RuntimeHotkeys)
                && SameContent(CustomFunctions, other.CustomFunctions) && SameContent(Hooks, other.Hooks)
                && CustomLua == other.CustomLua && SameContent(SchemeSwitchBindings, other.SchemeSwitchBindings);
        }

        internal bool SchemeBindingsEqual(KeyEnhancementConfiguration other, string id)
        {
            StoreSelectedScheme(); other.StoreSelectedScheme();
            var current = Schemes.First(item => item.Id == id);
            var previous = other.Schemes.FirstOrDefault(item => item.Id == id);
            return previous != null && SameContent(current.NativeBindings, previous.NativeBindings)
                && SameContent(current.Rules, previous.Rules) && SameContent(current.Suppressions, previous.Suppressions)
                && SameContent(current.NativeAbilitySuppressions, previous.NativeAbilitySuppressions);
        }

        static bool SameContent(object left, object right)
        {
            if (object.Equals(left, right)) return true;
            if (left == null || right == null) return false;
            Type type = left.GetType();
            if (type == right.GetType())
            {
                FieldInfo[] fields;
                if (ContentFields.TryGetValue(type, out fields))
                {
                    foreach (var field in fields)
                    {
                        object leftValue = field.GetValue(left), rightValue = field.GetValue(right);
                        if (field.FieldType == typeof(object) || field.FieldType == typeof(object[]))
                        {
                            if (!object.ReferenceEquals(leftValue, rightValue) && CanonicalJson(leftValue) != CanonicalJson(rightValue)) return false;
                        }
                        else if (!SameContent(leftValue, rightValue)) return false;
                    }
                    return true;
                }
                if (type.IsPrimitive || type.IsEnum || type == typeof(string) || type == typeof(decimal)) return false;
            }
            var leftItems = left as IList; var rightItems = right as IList;
            if (leftItems != null && rightItems != null)
            {
                if (leftItems.Count != rightItems.Count) return false;
                for (int i = 0; i < leftItems.Count; i++)
                    if (!SameContent(leftItems[i], rightItems[i])) return false;
                return true;
            }
            // Payloads and custom values retain JSON's dictionary and number semantics.
            return CanonicalJson(left) == CanonicalJson(right);
        }
    }
}
