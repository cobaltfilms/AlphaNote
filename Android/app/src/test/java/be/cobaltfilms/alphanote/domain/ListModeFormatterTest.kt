package be.cobaltfilms.alphanote.domain

import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * Mise en liste : mêmes cas que ListModeFormatterTests.swift (macOS).
 * Convertir une note coupe ses énumérations (« pain, lait ») en lignes ;
 * le reste du texte est gardé tel quel.
 */
class ListModeFormatterTest {
    private fun listed(content: String) = ListModeFormatter.normalizeForListMode(content, forceListHeader = true)

    /** Déjà vrai avant (CoreLogicTests.swift) : énumération coupée, titre gardé. */
    @Test fun conversionSplitsCommasAndKeepsHeadings() =
        assertEquals("list\npain\nlait\n# Frais\nbeurre", listed("pain, lait\n# Frais\nbeurre"))

    /** « 1,5 kg » est un nombre, pas deux éléments. */
    @Test fun decimalCommaIsNotASeparator() = assertEquals("list\nFarine 1,5 kg\nsucre", listed("Farine 1,5 kg, sucre"))

    /** Un en-tête précédé d'espaces reste l'en-tête (pas de second « list »). */
    @Test fun indentedHeaderIsTheHeader() {
        assertEquals("list\nmilk", listed("  list\nmilk"))
        assertEquals("list: Courses\nmilk", listed("\n  list: Courses\nmilk"))
    }

    /** Une liste garde ses lignes : rien n'est coupé aux virgules. */
    @Test fun aListKeepsItsLines() {
        val list = "list: Voyage\nRome, Italie\n* 1 oignon, émincé"
        assertEquals(list, listed(list))
    }

    /**
     * Ce que la demande « recette » écrit (ingrédients à puce, source, puis l'ancienne note)
     * passe tel quel : ni « 1,5 kg », ni « 1 oignon, émincé », ni le texte de la note d'avant ne sont coupés.
     */
    @Test fun recipeBlockAndThePreviousNoteAreKept() {
        val recipe = "list: Crêpes\n* 1,5 kg de farine\n* 1 oignon, émincé\n// https://example.org/recette\n\nRéunion lundi, salle B"
        assertEquals(recipe, listed(recipe))
    }

    /** Puces, rappels, thèmes et pièces jointes ne sont jamais coupés. */
    @Test fun conversionNeverSplitsBulletsOrStructuralLines() {
        val text = "pain, lait\n- œufs, beurre\nrappel 2026-12-21 09:00 : notification, sonnerie\nthème : Maison, jardin\n![photo, cuisine](att:photo-1.jpg)"
        assertEquals(
            "list\npain\nlait\n- œufs, beurre\nrappel 2026-12-21 09:00 : notification, sonnerie\nthème : Maison, jardin\n![photo, cuisine](att:photo-1.jpg)",
            listed(text)
        )
    }

    /** Lignes vides entre les groupes et retraits gardés ; seules celles du début et de la fin partent. */
    @Test fun blankLinesAndIndentationAreKept() =
        assertEquals("list\npain\n\nFrais\n  beurre", listed("list\n\npain\n\nFrais\n  beurre\n\n"))

    /** L'appelant peut le dire : une note convertie dont l'en-tête vient d'être posé est coupée ; une liste ne l'est pas. */
    @Test fun callerDecidesWhetherCommasSplit() {
        assertEquals("list: Courses\npain\nlait", ListModeFormatter.normalizeForListMode("list: Courses\npain, lait", forceListHeader = true, splitCommas = true))
        assertEquals("list\npain, lait", ListModeFormatter.normalizeForListMode("pain, lait", forceListHeader = true, splitCommas = false))
    }

    /** Une fin de ligne Windows est un seul saut de ligne. */
    @Test fun windowsLineEndingsAreOneBreak() = assertEquals("list\npain\nlait", listed("pain\r\nlait"))
}
