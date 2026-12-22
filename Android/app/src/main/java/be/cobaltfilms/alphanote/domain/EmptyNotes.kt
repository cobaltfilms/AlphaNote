package be.cobaltfilms.alphanote.domain

import be.cobaltfilms.alphanote.model.Note
import be.cobaltfilms.alphanote.model.isAppleWhitespaceOrNewline

/**
 * Note vide : ni texte (espaces et retours à la ligne ne comptent pas), ni
 * titre, ni épingle, et dans la liste (pas archivée). Le nettoyage
 * automatique ne supprime qu'elle, et elle seule part sans confirmation —
 * sauf la note d'une note vocale en cours (voir NoteViewModel). Même règle
 * que `Note.isDisposable` (macOS/iOS), avec les mêmes espaces
 * (CharacterSet.whitespacesAndNewlines, docs/vectors/empty-notes.json) : les
 * mêmes notes sont nettoyées sur chaque appareil. Une note rangée n'est jamais
 * vide (« thème : Courses » seul, absorbé, laisse un texte vide et une étagère).
 */
object EmptyNotes {
    fun isDisposable(note: Note): Boolean =
        note.content.all(::isAppleWhitespaceOrNewline) && note.title.all(::isAppleWhitespaceOrNewline) &&
            !note.isPinned && !note.archived && note.shelfName == null
}
