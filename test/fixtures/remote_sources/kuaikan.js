class Kuaikan extends ComicSource {
    name = "快看漫画"
    key = "kuaikan"
    version = "1.0.0"
    minAppVersion = "4.0.0"
    url = "https://raw.githubusercontent.com/liyw0205/pica_configs/master/kuaikan.js"
    account = null
    baseUrl = "https://www.kuaikanmanhua.com"

    // Decode only Nuxt's literal/reference serialization, never execute site code.
    parseState(script) {
        if (typeof script !== "string" || script.length > 2000000) throw "Invalid Kuaikan state size"
        let wrapper = script.trim().match(/^window\.__NUXT__=\(function\(([\w$,]*)\)\{([\s\S]*)\}\(([\s\S]*)\)\);$/)
        if (!wrapper) throw "Unsupported Kuaikan state"
        let names = wrapper[1] ? wrapper[1].split(",") : []
        if (new Set(names).size !== names.length || names.some(n => !/^[A-Za-z_$][\w$]*$/.test(n))) throw "Invalid Kuaikan references"
        let refs = Object.create(null), nodes = 0
        let forbidden = key => ["__proto__", "prototype", "constructor"].includes(String(key))
        let reader = text => {
            let position = 0, token
            let pattern = /"(?:[^"\\]|\\.)*"|-?(?:0|[1-9]\d*)(?:\.\d+)?(?:e[+-]?\d+)?|[A-Za-z_$][\w$]*|[{}\[\]():;,=.]/iy
            let peek = () => {
                if (token !== undefined) return token
                while (position < text.length && /\s/.test(text[position])) position++
                if (position === text.length) return null
                pattern.lastIndex = position
                let match = pattern.exec(text)
                if (!match) throw "Invalid Kuaikan state token"
                position = pattern.lastIndex
                return token = match[0]
            }
            let take = expected => {
                let value = peek()
                if (value === null || (expected !== undefined && value !== expected)) throw "Invalid Kuaikan state syntax"
                token = undefined
                return value
            }
            let value = (depth = 0) => {
                if (++nodes > 200000 || depth > 80) throw "Kuaikan state limit exceeded"
                let t = take()
                if (t === "{" || t === "[") {
                    let array = t === "[", result = array ? [] : Object.create(null), end = array ? "]" : "}"
                    if (peek() !== end) {
                        do {
                            if (array) result.push(value(depth + 1))
                            else {
                                let key = take()
                                if (key.startsWith('"')) key = JSON.parse(key)
                                else if (!/^[A-Za-z_$][\w$]*$/.test(key)) throw "Invalid Kuaikan state key"
                                if (forbidden(key) || Object.prototype.hasOwnProperty.call(result, key)) throw "Invalid Kuaikan state key"
                                take(":")
                                result[key] = value(depth + 1)
                            }
                            if (peek() !== ",") break
                            take(",")
                        } while (true)
                    }
                    take(end)
                    return result
                }
                if (t.startsWith('"')) return JSON.parse(t)
                if (/^-?\d/.test(t)) {
                    let number = Number(t)
                    if (!Number.isFinite(number)) throw "Invalid Kuaikan number"
                    return number
                }
                if (t === "true" || t === "false") return t === "true"
                if (t === "null") return null
                if (t === "void") { take("0"); return undefined }
                if (t === "Array") {
                    take("(")
                    let length = Number(take())
                    if (!Number.isInteger(length) || length < 0 || length > 10000) throw "Invalid Kuaikan array size"
                    take(")")
                    return new Array(length)
                }
                if (!Object.prototype.hasOwnProperty.call(refs, t)) throw "Unknown Kuaikan state reference"
                return refs[t]
            }
            return {peek: peek, take: take, value: value}
        }
        let args = reader(wrapper[3]), values = []
        if (args.peek() !== null) {
            do {
                values.push(args.value())
                if (args.peek() !== ",") break
                args.take(",")
            } while (true)
        }
        if (args.peek() !== null || values.length !== names.length) throw "Invalid Kuaikan state arguments"
        names.forEach((name, i) => refs[name] = values[i])
        let body = reader(wrapper[2])
        while (body.peek() !== "return") {
            let target = refs[body.take()], key
            if (!target || typeof target !== "object") throw "Invalid Kuaikan assignment"
            if (body.peek() === ".") { body.take("."); key = body.take() }
            else { body.take("["); key = body.value(); body.take("]") }
            if (forbidden(key) || (Array.isArray(target) && (!Number.isInteger(key) || key < 0 || key >= target.length))) throw "Invalid Kuaikan assignment key"
            body.take("=")
            target[key] = body.value()
            body.take(";")
        }
        body.take("return")
        let state = body.value()
        if (body.peek() === ";") body.take(";")
        if (body.peek() !== null || !state || !Array.isArray(state.data) || !state.data[0]) throw "Invalid Kuaikan state result"
        return state.data[0]
    }

    async state(path) {
        let res = await Network.get(this.baseUrl + path, {Referer: this.baseUrl + "/"})
        if (res.status !== 200) throw "Kuaikan HTTP " + res.status
        let document = new HtmlDocument(res.body)
        let scripts = document.querySelectorAll("script").map(s => s.text.trim()).filter(s => s.startsWith("window.__NUXT__="))
        if (scripts.length !== 1) throw "Missing Kuaikan state"
        return this.parseState(scripts[0])
    }

    id(value) {
        let id = String(value)
        if (!/^[1-9]\d*$/.test(id)) throw "Invalid Kuaikan ID"
        return id
    }

    imageUrl(url, ep) {
        if (typeof url !== "string" || !/^https:\/\/[a-zA-Z0-9-]+\.(?:v3mh\.com|kkmh\.com)\/[\S]+$/.test(url)) throw "Invalid Kuaikan image URL"
        let chapter = url.match(/\/image\/c(\d+)\//)
        if (ep && (chapter ? chapter[1] !== ep : !/\/image\/\d{6}\//.test(url))) throw "Kuaikan image chapter mismatch"
        return url
    }

    cards(list) {
        if (!Array.isArray(list)) throw "Missing Kuaikan comic list"
        let ids = new Set()
        return Array.from(list, c => {
            if (!c) throw "Invalid Kuaikan comic list"
            let id = this.id(c.id)
            if (!c.title || ids.has(id)) throw "Invalid Kuaikan comic list"
            ids.add(id)
            return {id: id, title: c.title, cover: this.imageUrl(c.vertical_image_url || c.cover_image_url)}
        })
    }

    readable(chapter) {
        return chapter && chapter.locked_code === 200 && chapter.is_free === true &&
            chapter.locked === false && chapter.need_vip === false &&
            chapter.is_pay_comic === false && chapter.is_vip_exclusive === false
    }

    explore = [{title: "快看漫画", type: "singlePageWithMultiPart", load: async () => {
        let data = await this.state("/")
        let result = {"人气漫画": this.cards(data.popularityList)}
        for (let key of ["hotData", "recommendData"]) {
            if (!data[key] || !data[key].title) throw "Missing Kuaikan home section"
            result[data[key].title] = this.cards(data[key].list)
        }
        return result
    }}]

    search = {optionList: [], load: async (keyword, options, page) => {
        if (page !== 1) return {comics: [], maxPage: 1}
        let data = await this.state("/sou/" + encodeURIComponent(keyword))
        if (data.code !== 200 || data.searchValue !== keyword || !Array.isArray(data.allTopics)) throw "Invalid Kuaikan search response"
        return {comics: data.topicSource === "rcmd" ? [] : this.cards(data.allTopics), maxPage: 1}
    }}

    comic = {
        loadInfo: async (id) => {
            id = this.id(id)
            let data = await this.state("/web/topic/" + id + "/")
            let topic = data.res && data.res.data && data.res.data.topic_info
            if (!topic || data.res.code !== 200 || this.id(topic.id) !== id || !topic.title) throw "Kuaikan comic identity mismatch"
            if (!Array.isArray(topic.comics) || !topic.comics.length || topic.comics.length !== topic.comics_count) throw "Incomplete Kuaikan directory"
            let chapters = new Map(), access = {}
            for (let chapter of topic.comics) {
                let ep = this.id(chapter.id)
                if (!chapter.title || chapters.has(ep)) throw "Invalid Kuaikan chapter"
                access[ep] = this.readable(chapter)
                chapters.set(ep, chapter.title + (access[ep] ? "" : " [付费/VIP或受限]"))
            }
            this.saveData("chapter_access_" + id, access)
            return {title: topic.title, cover: this.imageUrl(topic.vertical_image_url || topic.cover_image_url),
                description: topic.description || "", chapters: chapters, chaptersComplete: true}
        },
        loadEp: async (id, ep) => {
            id = this.id(id)
            ep = this.id(ep)
            // Refresh access on every read; never trust a cached free/VIP decision.
            await this.comic.loadInfo(id)
            let access = this.loadData("chapter_access_" + id)
            if (!access || access[ep] !== true) throw "快看章节不存在或需要付费/VIP权限"
            let data = await this.state("/web/comic/" + ep + "/")
            let result = data.res && data.res.data, chapter = result && result.comic_info
            if (!chapter || data.res.code !== 200 || this.id(chapter.id) !== ep || !result.topic_info || this.id(result.topic_info.id) !== id) throw "Kuaikan reader identity mismatch"
            if (!this.readable(chapter)) throw "快看章节需要付费/VIP权限或暂不可读"
            let pages = chapter.comic_images
            if (!Array.isArray(pages) || !pages.length || pages.length > 10000) throw "Missing Kuaikan chapter images"
            let images = Array.from(pages, p => {
                if (!p || !(p.width > 0) || !(p.height > 0)) throw "Invalid Kuaikan image dimensions"
                return this.imageUrl(p.url1280 || p.url, ep)
            })
            if (new Set(images.map(url => url.split("?")[0])).size !== images.length) throw "Duplicate Kuaikan chapter image"
            return {images: images}
        },
        onImageLoad: (url, id, ep) => {
            this.imageUrl(url, this.id(ep))
            return {headers: {Referer: this.baseUrl + "/"}}
        },
        onThumbnailLoad: url => {
            this.imageUrl(url)
            return {headers: {Referer: this.baseUrl + "/"}}
        }
    }
}
